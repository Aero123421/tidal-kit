//! Read-only local telemetry. Nothing is collected until Reading.sample().
//! Missing counters are null. No process names, paths, IDs or network data.
const std = @import("std");
const os = @import("builtin").os.tag;
const Text = []const u8;
pub const system_name = switch (os) {
    .linux => "Linux",
    .macos => "macOS",
    .windows => "Windows",
    else => "Unsupported",
};
pub const max_cores = 256;

fn float(n: anytype) f64 {
    return @floatFromInt(n);
}

pub const Ticks = struct {
    total: u64,
    idle: u64,

    /// Fraction of busy time between two valid readings, range 0 to 1.
    pub fn busy(t: Ticks, old: Ticks) ?f64 {
        if (t.total <= old.total or t.idle < old.idle) return null;
        const all = t.total - old.total;
        const idle = t.idle - old.idle;
        if (idle > all) return null;
        return float(all - idle) / float(all);
    }
};

pub const Memory = struct {
    total: u64,
    available: u64,

    pub fn ratio(m: Memory) ?f64 {
        if (m.total == 0 or m.total < m.available) return null;
        return float(m.total - m.available) / float(m.total);
    }
};

pub const Reading = struct {
    cpu: ?Ticks = null,
    cores: [max_cores]?Ticks = @splat(null),
    core_count: usize = 0,
    ram: ?Memory = null,
    swap: ?Memory = null,
    load: ?[3]f64 = null,
    uptime: ?u64 = null,
    self_seconds: ?f64 = null,
    self_peak: ?u64 = null,

    /// Raw system counters plus CPU time and peak RSS of this process.
    /// Memory in bytes, uptime in seconds, load over 1, 5 and 15 minutes.
    pub fn sample() Reading {
        var r = Reading{};
        switch (os) {
            .linux => Linux.read(&r),
            .macos => Darwin.read(&r),
            .windows => Windows.read(&r),
            else => {},
        }
        if (os == .macos or os == .linux) {
            const usage = std.posix.getrusage(std.posix.rusage.SELF);
            if (usage.maxrss > 0) r.self_peak = @as(u64, @intCast(usage.maxrss)) *| (if (os == .macos) @as(u64, 1) else 1024);
            r.self_seconds = float(usage.utime.sec) + float(usage.stime.sec) + (float(usage.utime.usec) + float(usage.stime.usec)) / 1e6;
        }
        return r;
    }
};

fn parseNumber(s: Text) ?u64 {
    return std.fmt.parseInt(u64, s, 10) catch null;
}

const Linux = struct {
    fn file(path: Text, buf: []u8) ?Text {
        const f = std.fs.openFileAbsolute(path, .{}) catch return null;
        defer f.close();
        const n = f.readAll(buf) catch return null;
        if (n == buf.len) {
            const end = std.mem.lastIndexOfScalar(u8, buf, '\n') orelse return null;
            return buf[0 .. end + 1];
        }
        return buf[0..n];
    }

    fn ticks(line: Text) ?Ticks {
        var it = std.mem.tokenizeAny(u8, line, " \t");
        var total: u64 = 0;
        var idle: u64 = 0;
        // user, nice, system, idle, iowait, irq, softirq, steal.
        // Kernel guest fields duplicate time in user and nice.
        for (0..8) |idx| {
            const tok = it.next() orelse {
                if (idx < 4) return null;
                break;
            };
            const value = parseNumber(tok) orelse return null;
            total = std.math.add(u64, total, value) catch return null;
            if (idx == 3 or idx == 4) idle += value;
        }
        return .{ .total = total, .idle = idle };
    }

    fn cpu(r: *Reading, data: Text) void {
        var lines = std.mem.tokenizeScalar(u8, data, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "cpu")) break;
            const first_space = std.mem.indexOfAny(u8, line, " \t") orelse continue;
            const value = ticks(line[first_space..]) orelse continue;
            if (first_space == 3) {
                r.cpu = value;
            } else {
                const i = parseNumber(line[3..first_space]) orelse continue;
                r.core_count += 1;
                if (i < max_cores) r.cores[@intCast(i)] = value;
            }
        }
    }

    fn memory(r: *Reading, data: Text) void {
        var mem_total: ?u64 = null;
        var mem_available: ?u64 = null;
        var swap_total: ?u64 = null;
        var swap_free: ?u64 = null;
        var lines = std.mem.tokenizeScalar(u8, data, '\n');
        while (lines.next()) |line| {
            var it = std.mem.tokenizeAny(u8, line, " \t:");
            const key = it.next() orelse continue;
            const n = parseNumber(it.next() orelse continue) orelse continue;
            if (!std.mem.eql(u8, it.next() orelse continue, "kB")) continue;
            const bytes = std.math.mul(u64, n, 1024) catch continue;
            if (std.mem.eql(u8, key, "MemTotal")) mem_total = bytes;
            if (std.mem.eql(u8, key, "MemAvailable")) mem_available = bytes;
            if (std.mem.eql(u8, key, "SwapTotal")) swap_total = bytes;
            if (std.mem.eql(u8, key, "SwapFree")) swap_free = bytes;
        }
        if (mem_total != null and mem_available != null and mem_total.? > 0 and mem_total.? >= mem_available.?)
            r.ram = .{ .total = mem_total.?, .available = mem_available.? };
        if (swap_total != null and swap_free != null and swap_total.? >= swap_free.?)
            r.swap = .{ .total = swap_total.?, .available = swap_free.? };
    }

    fn load(data: Text) ?[3]f64 {
        var result: [3]f64 = undefined;
        var it = std.mem.tokenizeAny(u8, data, " \t\n");
        for (&result) |*slot| {
            slot.* = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
            if (!std.math.isFinite(slot.*) or slot.* < 0) return null;
        }
        return result;
    }

    fn read(r: *Reading) void {
        var buf: [128 * 1024]u8 = undefined;
        if (file("/proc/stat", &buf)) |data| cpu(r, data);
        if (file("/proc/meminfo", buf[0 .. 16 * 1024])) |data| memory(r, data);
        if (file("/proc/loadavg", buf[0..256])) |data| r.load = load(data);
        if (file("/proc/uptime", buf[0..256])) |data| {
            var it = std.mem.tokenizeAny(u8, data, " .\n");
            if (it.next()) |seconds| r.uptime = parseNumber(seconds);
        }
    }
};

const Darwin = struct {
    // mach/processor_info.h and mach/host_info.h. Returned Mach storage is
    // owned by the caller and released on every path after a successful call.
    extern "c" fn host_processor_info(host: u32, flavor: i32, count: *u32, info: *[*]u32, len: *u32) c_int;
    extern "c" fn host_statistics64(host: u32, flavor: i32, data: [*]u32, len: *u32) c_int;
    extern "c" fn getloadavg(loads: [*]f64, count: c_int) c_int;
    const Swap = extern struct { total: u64, avail: u64, used: u64, page_size: u32, encrypted: u32 };

    fn readSys(comptime T: type, name: [*:0]const u8) ?T {
        var out: T = undefined;
        var n: usize = @sizeOf(T);
        if (std.c.sysctlbyname(name, &out, &n, null, 0) != 0 or n != @sizeOf(T)) return null;
        return out;
    }

    fn read(r: *Reading) void {
        var loads: [3]f64 = undefined;
        if (getloadavg(&loads, 3) == 3) r.load = loads;
        if (std.posix.clock_gettime(.MONOTONIC)) |now| {
            if (now.sec >= 0) r.uptime = @intCast(now.sec);
        } else |_| {}
        if (readSys(Swap, "vm.swapusage")) |v| {
            if (v.total >= v.avail) r.swap = .{ .total = v.total, .available = v.avail };
        }
        const task = std.c.mach_task_self();
        const host = std.c.mach_host_self();
        if (host == 0) return;
        defer _ = std.c.mach_port_deallocate(task, host);
        // HOST_VM_INFO64, vm_statistics64. Only read free + inactive pages.
        var vm: [38]u32 align(8) = undefined;
        var len: u32 = vm.len;
        if (host_statistics64(host, 4, &vm, &len) == 0 and len >= 3) {
            if (readSys(u64, "hw.memsize")) |total| {
                const pages: u64 = @as(u64, vm[0]) + vm[2];
                const available = pages *| std.heap.pageSize();
                if (total != 0 and available <= total) r.ram = .{ .total = total, .available = available };
            }
        }
        var count: u32 = 0;
        var info: [*]u32 = undefined;
        var words: u32 = 0;
        if (host_processor_info(host, 2, &count, &info, &words) != 0) return;
        defer _ = std.c.vm_deallocate(task, @intFromPtr(info), @as(usize, words) * 4);
        if (count == 0 or count > words / 4) return;
        r.core_count = count;
        var all = Ticks{ .total = 0, .idle = 0 };
        for (0..count) |i| {
            const cpu = info[i * 4 ..][0..4];
            const t = Ticks{ .total = @as(u64, cpu[0]) + cpu[1] + cpu[2] + cpu[3], .idle = cpu[2] };
            all.total += t.total;
            all.idle += t.idle;
            if (i < max_cores) r.cores[i] = t;
        }
        r.cpu = all;
    }
};

const Windows = struct {
    const win = std.os.windows;
    const Time = win.FILETIME;
    const Status = extern struct {
        length: u32,
        load: u32,
        total: u64,
        avail: u64,
        page_total: u64,
        page_avail: u64,
        virtual_total: u64,
        virtual_avail: u64,
        extended: u64,
    };
    extern "kernel32" fn GlobalMemoryStatusEx(status: *Status) callconv(.winapi) i32;
    extern "kernel32" fn GetSystemTimes(idle: *Time, kernel: *Time, user: *Time) callconv(.winapi) i32;
    extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
    extern "kernel32" fn GetProcessTimes(process: win.HANDLE, created: *Time, exited: *Time, kernel: *Time, user: *Time) callconv(.winapi) i32;

    fn ticks(t: Time) u64 {
        return (@as(u64, t.dwHighDateTime) << 32) | t.dwLowDateTime;
    }

    fn read(r: *Reading) void {
        var status = std.mem.zeroes(Status);
        status.length = @sizeOf(Status);
        if (GlobalMemoryStatusEx(&status) != 0 and status.total > 0 and status.total >= status.avail)
            r.ram = .{ .total = status.total, .available = status.avail };
        r.uptime = GetTickCount64() / 1000;
        r.core_count = std.Thread.getCpuCount() catch 0;
        var idle: Time = undefined;
        var kernel: Time = undefined;
        var user: Time = undefined;
        var created: Time = undefined;
        var exited: Time = undefined;
        if (GetSystemTimes(&idle, &kernel, &user) != 0)
            r.cpu = .{ .total = ticks(kernel) +| ticks(user), .idle = ticks(idle) };
        if (GetProcessTimes(win.GetCurrentProcess(), &created, &exited, &kernel, &user) != 0)
            r.self_seconds = float(ticks(kernel) +| ticks(user)) / 1e7;
    }
};

test "CPU sample skips guest counters, handles gaps and reset" {
    var value = Reading{};
    Linux.cpu(&value, "cpu 5 10 10 80 1 2 3 4 5 9\ncpu2 5 10 10 80 1 2 3 4 5 9\ncpu300 3 4 5 6\n");
    try std.testing.expectEqual(115, value.cpu.?.total);
    try std.testing.expectEqual(81, value.cores[2].?.idle);
    try std.testing.expect(value.cores[1] == null and value.core_count == 2);
    try std.testing.expectEqual(@as(f64, 0.5), value.cpu.?.busy(.{ .idle = 80, .total = 113 }).?);
    try std.testing.expect(value.cpu.?.busy(value.cpu.?) == null and value.cpu.?.busy(.{ .total = 150, .idle = 90 }) == null);
    try std.testing.expect(Linux.ticks("0 1 2") == null and Linux.ticks("1 2 3 18446744073709551615") == null);
}

test "memory and load reject missing or inconsistent readings" {
    var value = Reading{};
    Linux.memory(&value, "MemTotal: 1024 kB\nMemAvailable: 256 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n");
    try std.testing.expectEqual(@as(f64, 0.75), value.ram.?.ratio().?);
    try std.testing.expectEqual(262144, value.ram.?.available);
    try std.testing.expect(value.swap.?.ratio() == null);
    value = .{};
    Linux.memory(&value, "MemTotal: 256 kB\nMemAvailable: 300 kB\nSwapFree: 0 kB\n");
    try std.testing.expect(value.ram == null and value.swap == null);
    try std.testing.expect(Linux.load("NaN 0 1") == null and Linux.load("1 -1 2") == null);
    try std.testing.expectEqual(@as(f64, 0.56), Linux.load("0.12 0.34 0.56 4/10 11").?[2]);
}
