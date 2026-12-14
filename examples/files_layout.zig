//! Optional development mode. Only --inspect-layout opts in. A capture
//! draws the normal Files view at the requested size, then freezes it.
const std = @import("std");
const ui = @import("tidal");
const files = @import("files.zig");
const cli = @import("files_cli.zig");
const Viewer = ui.inspection.Viewer;

/// Borrowed during a single draw. Record only geometry and static IDs.
pub const Trace = struct {
    sink: ui.inspection.Sink,
    selected: ?usize = null,

    pub fn hints(self: *Trace, bar: ui.Canvas, actions: []const files.Footer.Action, layout: *const ui.hints.BarLayout) void {
        const parent = self.sink.note(.hint_bar, null, ui.data.area(bar), .{ .part = .footer });
        for (layout.placements(), actions) |slot, action| {
            const command = action.id orelse continue;
            if (slot.disabled or slot.bounds.w == 0) continue;
            switch (command) {
                inline else => |id| _ = self.sink.note(.hint, @tagName(id), ui.data.area(bar.view(slot.bounds)), .{
                    .parent = parent,
                    .pointer = true,
                }),
            }
        }
    }
};

pub const Mode = struct {
    size: cli.Size,
    requested: bool = true,
    resuming: bool = false,
    viewer: ?Viewer = null,

    pub fn deinit(self: *Mode) void {
        if (self.viewer) |*v| v.deinit();
        self.viewer = null;
    }

    pub fn event(self: *Mode, ev: ui.input.Event) ?ui.app.Action {
        if (self.requested or self.resuming) return .redraw;
        const toggle = ev == .key and ev.key.code == .f12 and !ev.key.mods.ctrl and !ev.key.mods.alt;
        if (self.viewer) |*v| {
            const result = if (toggle) ui.app.Action.quit else v.event(ev);
            if (result != .quit) return result;
            self.deinit();
            // The app must draw its own hit map before taking input again.
            self.resuming = true;
            return .redraw;
        }
        if (!toggle) return null;
        self.requested = true;
        return .redraw;
    }

    pub fn capture(self: *Mode, m: *files.Model, focused: bool) !void {
        self.requested = false;
        var grid = try ui.Grid.init(m.a, self.size.w, self.size.h);
        defer grid.deinit();
        const records = try m.a.alloc(ui.inspection.Record, @min(self.size.h, m.count) * 2 + 24);
        defer m.a.free(records);
        var trace = Trace{ .sink = ui.inspection.Sink.init(records) };
        trace.sink.reset(true);
        // A simulated resize can move scroll offsets, including the start
        // of the F2 path and the query editor. Paint a copy. It borrows the
        // immutable directory and buffers and owns only a newly read preview.
        const sample = try m.a.create(files.Model);
        defer m.a.destroy(sample);
        sample.* = m.*;
        sample.trace = &trace;
        sample.footer = .{};
        m.footer.invalidate();
        defer if (m.detail.data == null) {
            if (sample.detail.data) |*new| new.deinit();
        };
        sample.drawApp(grid.canvas(), focused);
        self.viewer = try Viewer.capture(m.a, grid.canvas(), &trace.sink);
        const v = &self.viewer.?;
        v.system = m.system;
        if (!focused) _ = v.event(.{ .focus = false });
        // Start on the selected name, at the actual clipping mark if any.
        if (trace.selected) |i| {
            v.select(i);
            const r = trace.sink.records()[i];
            if (r.clipped and r.content.h > 0) {
                for (r.content.x..r.content.x + r.content.w) |x| {
                    if (grid.canvas().get(x, r.content.y).cp == '…') {
                        v.selectAt(x, r.content.y);
                        break;
                    }
                }
            }
        }
    }
};
