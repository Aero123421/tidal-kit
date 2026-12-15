//! Native Tidal Kit ABI adapter. Keep each handle on one thread.
const std = @import("std");

/// All declarations from the SDK's tidal.h, translated at build time.
pub const c = @import("c");

pub const Mode = enum { auto, rgb, indexed, mono };
pub const SvgOptions = struct { vector_dots: bool = false };
pub const LiveAction = union(enum) { update, log: []const u8, finish, clear };
pub const LiveOutput = enum { tty, plain };
pub const LiveStream = enum { stdout, stderr };
pub const LiveSize = struct { width: u32, height: u32 };

/// Usable VT dimensions for a process output stream, independent of stdin.
/// Width already leaves a column for wrapping. Use .plain when unavailable.
pub fn liveSize(stream: LiveStream) ?LiveSize {
    if (!@hasDecl(c, "tidal_live_size")) return null;
    const which: u32 = switch (stream) {
        .stdout => c.TIDAL_LIVE_STDOUT,
        .stderr => c.TIDAL_LIVE_STDERR,
    };
    var size: [2]u32 = undefined;
    if (c.tidal_live_size(which, &size) == 0) return null;
    return .{ .width = size[0], .height = size[1] };
}

/// An owned canvas from init must be deinitialized once. Copies, including
/// the argument to draw, borrow the handle. Only the owner may resize it.
pub const Canvas = struct {
    ctx: *c.tidal_ctx,
    w: u32,
    h: u32,

    pub const Style = struct { fg: u24 = 0xffffff, bg: u24 = 0, attrs: u32 = 0 };

    pub fn init(w: u32, h: u32) !Canvas {
        try checkAbi();
        const ctx = c.tidal_create(w, h) orelse return error.CreateFailed;
        return .{ .ctx = ctx, .w = w, .h = h };
    }

    pub fn deinit(self: Canvas) void {
        c.tidal_destroy(self.ctx);
    }

    pub fn resize(self: *Canvas, w: u32, h: u32) !void {
        if (w == self.w and h == self.h) return;
        if (c.tidal_resize(self.ctx, w, h) == 0) return error.ResizeFailed;
        self.w = w;
        self.h = h;
    }

    /// Owned canvases start in RGB. Auto reads terminal hints once per call.
    pub fn setMode(self: Canvas, mode: Mode) !void {
        const value: u32 = switch (mode) {
            .auto => c.tidal_terminal_mode(),
            .rgb => 0,
            .indexed => 1,
            .mono => 2,
        };
        if (c.tidal_set_mode(self.ctx, value) == 0) return error.SetModeFailed;
    }

    pub fn clear(self: Canvas, bg: u24) void {
        c.tidal_clear(self.ctx, bg);
    }

    /// Paint one UTF-8 line and return the number of cells written.
    pub fn text(self: Canvas, x: u32, y: u32, s: []const u8, style: Style) !u32 {
        if (s.len > 1 << 20) return error.TextTooLong;
        return c.tidal_text(self.ctx, x, y, self.w -| x, s.ptr, @intCast(s.len), style.fg, style.bg, style.attrs);
    }

    /// Plain UTF-8 with spaces retained and LF between rows. A short
    /// destination is left untouched. Leaves ANSI and image panes pending.
    pub fn snapshot(self: Canvas, buf: []u8) ![]const u8 {
        const cap: u32 = @intCast(@min(buf.len, std.math.maxInt(u32)));
        const n = c.tidal_snapshot(self.ctx, buf.ptr, cap);
        if (n == std.math.maxInt(u32)) return error.SnapshotFailed;
        if (n > cap) return error.BufferTooSmall;
        return buf[0..n];
    }

    /// Required UTF-8 bytes for the current grid, at most 64 MiB.
    pub fn snapshotSvgSize(self: Canvas, options: SvgOptions) !usize {
        return self.svg(null, options);
    }

    /// Write a standalone SVG in the active output mode. Image panes appear
    /// as cells. Leave ANSI and graphics pending, and short buffers untouched.
    pub fn snapshotSvg(self: Canvas, buf: []u8, options: SvgOptions) ![]const u8 {
        const n = try self.svg(buf, options);
        if (n > buf.len) return error.BufferTooSmall;
        return buf[0..n];
    }

    fn svg(self: Canvas, buf: ?[]u8, options: SvgOptions) !usize {
        if (!@hasDecl(c, "tidal_snapshot_svg")) return error.SvgUnavailable;
        const cap: u32 = if (buf) |b| @intCast(@min(b.len, std.math.maxInt(u32))) else 0;
        const n = c.tidal_snapshot_svg(self.ctx, @intFromBool(options.vector_dots), if (buf) |b| b.ptr else null, cap);
        if (n > 64 * 1024 * 1024) return error.SnapshotFailed;
        return n;
    }

    /// Commits an ANSI diff for a custom output stream. The slice is borrowed
    /// until the next render, resize or deinit. Invalidate if output is lost.
    pub fn render(self: Canvas) ![]const u8 {
        return self.frame(c.tidal_render(self.ctx));
    }

    /// Borrow relative VT output for an inline prompt. Begin on a fresh
    /// line with wrap disabled and reserve the display from that line down.
    pub fn renderInline(self: Canvas) ![]const u8 {
        return self.frame(c.tidal_render_inline(self.ctx));
    }

    /// Borrow progress output until the next render, resize or deinit.
    /// Use one ordered stream. Start .tty on a fresh line and reserve the
    /// rows below it. For pipes, .plain emits only logs and the final grid.
    /// Keep log text separate from the canvas's borrowed render buffer.
    pub fn renderLive(self: Canvas, action: LiveAction, output: LiveOutput) ![]const u8 {
        const kind: u32 = switch (action) {
            .update => c.TIDAL_LIVE_UPDATE,
            .log => c.TIDAL_LIVE_LOG,
            .finish => c.TIDAL_LIVE_FINISH,
            .clear => c.TIDAL_LIVE_CLEAR,
        };
        const text_bytes = if (action == .log) action.log else "";
        if (text_bytes.len > 1 << 20) return error.TextTooLong;
        const plain = @intFromBool(output == .plain);
        return self.frame(c.tidal_render_live(self.ctx, kind, plain, text_bytes.ptr, @intCast(text_bytes.len)));
    }

    fn frame(self: Canvas, n: u32) ![]const u8 {
        if (n == std.math.maxInt(u32)) return error.RenderFailed;
        if (n == 0) return "";
        return c.tidal_output(self.ctx)[0..n];
    }

    pub fn invalidate(self: Canvas) void {
        c.tidal_invalidate(self.ctx);
    }
};

/// One immutable ANSI log line. Deinitialize once. Copies borrow the handle.
pub const IndexedAnsiLine = struct {
    pub const available = @hasDecl(c, "tidal_ansi_index_create");
    const Handle = if (available) c.tidal_ansi_index else opaque {};
    handle: *Handle,

    pub const Match = struct { start: u32, end: u32 };
    pub const FindOptions = struct { case_sensitive: bool = false, backward: bool = false };
    pub const Highlight = struct { match: Match, style: Canvas.Style };
    pub const Options = struct {
        style: Canvas.Style = .{},
        scroll: u32 = 0,
        colors: enum(u32) {
            all = c.TIDAL_ANSI_ALL,
            foreground = c.TIDAL_ANSI_FOREGROUND,
            plain = c.TIDAL_ANSI_PLAIN,
        } = .all,
        ellipsis: bool = false,
        highlight: ?Highlight = null,
    };

    /// Copy up to the first LF from at most 1 MiB of arbitrary bytes.
    /// Tab stops are fixed for the lifetime of the index. Zero means one.
    pub fn init(bytes: []const u8, tab_stop: u8) !IndexedAnsiLine {
        if (!available) return error.IndexedAnsiUnavailable;
        try checkAbi();
        if (bytes.len > 1 << 20) return error.TextTooLong;
        const handle = c.tidal_ansi_index_create(bytes.ptr, @intCast(bytes.len), tab_stop) orelse return error.IndexCreateFailed;
        return .{ .handle = handle };
    }

    pub fn deinit(self: IndexedAnsiLine) void {
        if (available) c.tidal_ansi_index_destroy(self.handle);
    }

    pub fn width(self: IndexedAnsiLine) !u32 {
        if (!available) return error.IndexedAnsiUnavailable;
        const n = c.tidal_ansi_index_width(self.handle);
        if (n == c.TIDAL_RENDER_ERROR) return error.MeasureFailed;
        return n;
    }

    /// First visible literal match in display columns [start, end), before
    /// scrolling. An empty query or a miss returns null.
    pub fn find(self: IndexedAnsiLine, query: []const u8) !?Match {
        if (!available) return error.IndexedAnsiUnavailable;
        if (query.len > 512) return error.InvalidQuery;
        var columns: [2]u32 = undefined;
        const result = c.tidal_ansi_index_find(self.handle, query.ptr, @intCast(query.len), &columns);
        return decodeMatch(result, &columns);
    }

    /// Optionally match case or find the last occurrence, including overlaps.
    /// Older indexed-line SDKs support only the default search.
    pub fn findWithOptions(self: IndexedAnsiLine, query: []const u8, options: FindOptions) !?Match {
        if (!available) return error.IndexedAnsiUnavailable;
        if (!options.case_sensitive and !options.backward) return self.find(query);
        if (!@hasDecl(c, "tidal_ansi_index_find_ex")) return error.SearchOptionsUnavailable;
        if (query.len > 512) return error.InvalidQuery;
        var flags: u32 = if (options.backward) c.TIDAL_SEARCH_BACKWARD else 0;
        if (!options.case_sensitive) flags |= c.TIDAL_SEARCH_IGNORE_CASE;
        var columns: [2]u32 = undefined;
        const result = c.tidal_ansi_index_find_ex(self.handle, query.ptr, @intCast(query.len), flags, &columns);
        return decodeMatch(result, &columns);
    }

    fn decodeMatch(result: u32, columns: *const [2]u32) !?Match {
        return switch (result) {
            0 => null,
            1 => .{ .start = columns[0], .end = columns[1] },
            else => error.InvalidQuery,
        };
    }

    /// Paint at most max_cells on one row. Scroll and highlight use the
    /// original line's display columns. Returns the number of cells drawn.
    pub fn draw(self: IndexedAnsiLine, canvas: Canvas, x: u32, y: u32, max_cells: u32, options: Options) !u32 {
        if (!available) return error.IndexedAnsiUnavailable;
        const mark: ?[5]u32 = if (options.highlight) |h|
            .{ h.match.start, h.match.end, h.style.fg, h.style.bg, h.style.attrs }
        else
            null;
        const s = options.style;
        const n = c.tidal_ansi_index_draw(
            canvas.ctx,
            self.handle,
            x,
            y,
            max_cells,
            s.fg,
            s.bg,
            s.attrs,
            options.scroll,
            @backingInt(options.colors),
            @intFromBool(options.ellipsis),
            if (mark) |*words| words else null,
        );
        if (n == c.TIDAL_RENDER_ERROR) return error.InvalidHighlight;
        return n;
    }
};

/// Host-endian fields from the six-word ABI. See tidal.h for kind-specific
/// meanings (including mouse, focus and bracketed paste).
pub const Event = struct {
    kind: u32,
    code: u32 = 0,
    cp: u32 = 0,
    mods: u32 = 0,
    x: u32 = 0,
    y: u32 = 0,

    /// Six little-endian words for native widgets such as tidal_textarea_event.
    pub fn words(self: Event) [6]u32 {
        var raw = [6]u32{ self.kind, self.code, self.cp, self.mods, self.x, self.y };
        for (&raw) |*w| w.* = std.mem.nativeToLittle(u32, w.*);
        return raw;
    }

    fn fromWords(raw: [6]u32) Event {
        var fields = raw;
        for (&fields) |*w| w.* = std.mem.littleToNative(u32, w.*);
        return .{ .kind = fields[0], .code = fields[1], .cp = fields[2], .mods = fields[3], .x = fields[4], .y = fields[5] };
    }

    /// Only an unmodified character key may trigger a plain shortcut.
    pub fn plainChar(self: Event) ?u32 {
        if (self.kind != c.TIDAL_KEY or self.code != c.TIDAL_KEY_CHAR or self.mods != 0) return null;
        return self.cp;
    }
};

pub const App = struct {
    handle: *c.tidal_app,
    pub const Options = struct {
        /// Foreground CLI only. Temporarily own process signals until close.
        standalone: bool = false,
        /// App.run canvas. Manual loops choose their own Canvas.setMode.
        mode: Mode = .auto,
        mouse: bool = false,
        tick_ms: u32 = 0,
        /// Set false to deliver Ctrl+C to update. Offer another way to quit.
        quit_on_ctrl_c: bool = true,
        /// Ignore input while the terminal reports focus loss.
        focused_input: bool = false,
        /// Use the foreground terminal or attached Windows console.
        controlling_tty: bool = false,
        /// Reserve up to 8192 rows below the prompt. Requires mouse off.
        /// Zero uses the alternate screen. Live Windows sessions require zero.
        inline_rows: u32 = 0,

        fn validate(self: Options) !void {
            if (self.inline_rows > 8192 or (self.inline_rows != 0 and self.mouse))
                return error.InvalidOptions;
        }
    };
    pub const Action = enum { keep, redraw, quit };
    pub const Input = union(enum) { event: Event, tick };
    pub const Step = union(enum) { done, input: Input, draw: struct { w: u32, h: u32 } };

    /// Runs model.update(Input) !Action and model.draw(Canvas) !void.
    /// Restore the terminal before returning, including on callback errors.
    pub fn run(options: Options, model: anytype) !void {
        var canvas = try Canvas.init(1, 1);
        defer canvas.deinit();
        try canvas.setMode(options.mode);
        const app = try open(options);
        const result = app.loop(&canvas, model);
        try app.close();
        return result;
    }

    fn loop(self: App, canvas: *Canvas, model: anytype) !void {
        var dirty = false;
        while (true) {
            const step = try self.next(dirty);
            dirty = false;
            switch (step) {
                .done => return,
                .input => |input| switch (try model.update(input)) {
                    .keep => {},
                    .redraw => dirty = true,
                    .quit => return,
                },
                .draw => |size| {
                    try canvas.resize(size.w, size.h);
                    try model.draw(canvas.*);
                    try self.present(canvas.*);
                },
            }
        }
    }

    /// Manual loop. Pair each successful open with exactly one close.
    pub fn open(options: Options) !App {
        try checkAbi();
        try options.validate();
        if (options.inline_rows != 0 and @import("builtin").os.tag == .windows)
            return error.InvalidOptions;
        var flags: u32 = if (options.controlling_tty) c.TIDAL_CONTROLLING_TTY else 0;
        if (options.standalone) flags |= c.TIDAL_STANDALONE;
        if (!options.quit_on_ctrl_c) flags |= c.TIDAL_HANDLE_CTRL_C;
        if (options.focused_input) {
            if (!@hasDecl(c, "TIDAL_FOCUSED_INPUT")) return error.FocusedInputUnavailable;
            flags |= c.TIDAL_FOCUSED_INPUT;
        }
        const handle = c.tidal_app_open_ex(@intFromBool(options.mouse), options.tick_ms, flags, options.inline_rows) orelse return error.OpenFailed;
        return .{ .handle = handle };
    }

    pub fn close(self: App) !void {
        if (c.tidal_app_close(self.handle) == 0) return error.CloseFailed;
    }

    /// Blocks for input, a tick, a draw request or EOF. By default, Ctrl+C quits. Present a
    /// canvas of the requested size after each draw before calling next again.
    pub fn next(self: App, redraw: bool) !Step {
        var words: [6]u32 = undefined;
        const kind = c.tidal_app_next(self.handle, @intFromBool(redraw), &words);
        switch (kind) {
            c.TIDAL_DONE => return .done,
            c.TIDAL_TICK => return .{ .input = .tick },
            c.TIDAL_EVENT, c.TIDAL_DRAW => {},
            else => return error.NextFailed,
        }
        if (kind == c.TIDAL_DRAW) return .{ .draw = .{
            .w = std.mem.littleToNative(u32, words[0]),
            .h = std.mem.littleToNative(u32, words[1]),
        } };
        return .{ .input = .{ .event = Event.fromWords(words) } };
    }

    pub fn present(self: App, canvas: Canvas) !void {
        if (c.tidal_app_present(self.handle, canvas.ctx) == 0) return error.PresentFailed;
    }
};

fn checkAbi() !void {
    if (c.tidal_version() != c.TIDAL_ABI_VERSION) return error.WrongAbi;
}

/// A searchable native list. Deinitialize exactly once. Copies borrow the handle.
pub const Picker = struct {
    handle: *c.tidal_picker,

    pub const Result = union(enum) { ignored, changed, rejected, cancelled, chosen: usize };

    /// Plain Enter inside a picker. Values match tidal_pick_confirmation.
    pub const Confirmation = enum(u32) {
        current = 1,
        checked = 2,
        pending_paste = 3,
        rejected = 4,
        too_small = 5,
        stale = 6,
        no_matches = 7,
        unreadable = 8,

        pub fn canConfirm(self: Confirmation) bool {
            return self == .current or self == .checked;
        }
    };

    /// The allocator is used only to pack the UTF-8 labels for the native copy.
    pub fn init(allocator: std.mem.Allocator, labels: []const []const u8) !Picker {
        try checkAbi();
        if (labels.len > 131072) return error.LabelsTooLarge;
        var n: usize = 0;
        for (labels) |label| {
            if (label.len >= (16 << 20) - n) return error.LabelsTooLarge;
            if (std.mem.findScalar(u8, label, 0) != null or !std.unicode.utf8ValidateSlice(label)) return error.InvalidLabel;
            n += label.len + 1;
        }
        const buf = try allocator.alloc(u8, n);
        defer allocator.free(buf);
        var offset: usize = 0;
        for (labels) |label| {
            @memcpy(buf[offset..][0..label.len], label);
            offset += label.len;
            buf[offset] = 0;
            offset += 1;
        }
        const handle = c.tidal_picker_create(buf.ptr, @intCast(n)) orelse return error.PickerCreateFailed;
        return .{ .handle = handle };
    }

    pub fn deinit(self: Picker) void {
        c.tidal_picker_destroy(self.handle);
    }

    pub fn reset(self: Picker) void {
        c.tidal_picker_reset(self.handle);
    }

    /// Current number of matches.
    pub fn count(self: Picker) usize {
        return c.tidal_picker_count(self.handle);
    }

    /// Original zero-based label index, or null with no matches.
    pub fn selected(self: Picker) ?usize {
        const n = c.tidal_picker_selected(self.handle);
        return if (n == 0) null else n - 1;
    }

    /// Read without sending an event. Null means an older SDK or an unknown
    /// status. The host still owns focus, routing and validation.
    pub fn confirmation(self: Picker) ?Confirmation {
        if (!@hasDecl(c, "tidal_picker_confirmation")) return null;
        return std.enums.fromInt(Confirmation, c.tidal_picker_confirmation(self.handle));
    }

    /// Route every event of a paste, including its boundaries, in order.
    pub fn update(self: Picker, event: Event) !Result {
        return switch (c.tidal_picker_event(self.handle, &event.words())) {
            std.math.maxInt(u32) => error.InvalidEvent,
            c.TIDAL_PICK_IGNORED => .ignored,
            c.TIDAL_PICK_CHANGED => .changed,
            c.TIDAL_PICK_CANCELLED => .cancelled,
            c.TIDAL_PICK_REJECTED => .rejected,
            else => |n| .{ .chosen = n - c.TIDAL_PICK_CHOSEN },
        };
    }

    /// Paint and update the hit region. Pass null for the default theme.
    pub fn draw(self: Picker, canvas: Canvas, area: c.tidal_rect, focused: bool, theme: ?*const c.tidal_theme) !void {
        if (c.tidal_picker_draw(self.handle, canvas.ctx, &area, @intFromBool(focused), theme) != 1) return error.PickerDrawFailed;
    }
};

/// Drive an app model with explicit input and ticks. No clock or terminal.
pub fn TestScreen(comptime Model: type) type {
    return struct {
        const Self = @This();
        model: *Model,
        canvas: Canvas,
        parser: *anyopaque,
        dirty: bool = true,
        finished: bool = false,
        quit_on_ctrl_c: bool = true,
        focused: bool = true,
        focused_input: bool = false,
        pasting: bool = false,
        pressed: u3 = 0,
        inline_rows: u32 = 0,
        physical_height: u32 = 0,

        /// Borrow model until deinit. This screen owns its canvas and parser.
        pub fn init(model: *Model, w: u32, h: u32) !Self {
            const canvas = try Canvas.init(w, h);
            errdefer canvas.deinit();
            const parser = c.tidal_alloc(c.tidal_parser_size()) orelse return error.OutOfMemory;
            errdefer c.tidal_free(parser, c.tidal_parser_size());
            if (c.tidal_parser_reset(parser) == 0) return error.ParserFailed;
            return .{ .model = model, .canvas = canvas, .parser = parser, .physical_height = h };
        }

        /// Use physical terminal dimensions and the app's layout, mode and
        /// input policy. Auto stays RGB. No terminal setup or automatic ticks.
        pub fn initWithOptions(model: *Model, w: u32, h: u32, options: App.Options) !Self {
            try options.validate();
            if (h > 8192) return error.CreateFailed;
            var screen = try init(model, w, canvasHeight(h, options.inline_rows));
            errdefer screen.deinit();
            // Ignoring mouse events after decoding would still let a stale
            // click suppress the prompt's next Enter in the same read.
            if (options.inline_rows != 0 and @hasDecl(c, "TIDAL_INLINE_INPUT"))
                screen.parserControl(c.TIDAL_INLINE_INPUT);
            if (options.mode != .auto) try screen.canvas.setMode(options.mode);
            screen.quit_on_ctrl_c = options.quit_on_ctrl_c;
            screen.focused_input = options.focused_input;
            screen.inline_rows = options.inline_rows;
            screen.physical_height = h;
            return screen;
        }

        fn canvasHeight(h: u32, rows: u32) u32 {
            return if (rows == 0) h else @min(h, rows);
        }

        pub fn deinit(self: Self) void {
            c.tidal_free(self.parser, c.tidal_parser_size());
            self.canvas.deinit();
        }

        /// Deliver a normalized event or an explicit tick. Ctrl+C quits by default.
        pub fn dispatch(self: *Self, input: App.Input) !void {
            if (self.finished) return;
            if (input == .event) {
                const e = input.event;
                // Mouse coordinates refer to the window, not the prompt.
                if (self.inline_rows != 0 and e.kind == c.TIDAL_MOUSE) return;
                if (self.quit_on_ctrl_c and e.kind == c.TIDAL_KEY and e.code == c.TIDAL_KEY_CHAR and e.cp == 'c' and e.mods == c.TIDAL_CTRL) {
                    self.finished = true;
                    return;
                }
                if (e.kind == c.TIDAL_FOCUS) {
                    const focused = e.cp != 0;
                    if (focused != self.focused) {
                        if (self.focused_input and @hasDecl(c, "TIDAL_RETIRE_FOCUS"))
                            self.parserControl(c.TIDAL_RETIRE_FOCUS)
                        else
                            self.retirePointer();
                        self.pasting = false;
                        self.pressed = 0;
                    }
                    self.focused = focused;
                    self.dirty = true;
                    if (focused) self.canvas.invalidate();
                } else if (self.focused_input and !self.acceptsInput(e)) return;
            }
            errdefer self.finished = true;
            switch (try self.model.update(input)) {
                .keep => {},
                .redraw => self.dirty = true,
                .quit => self.finished = true,
            }
        }

        // Paste tails and drags need an opener delivered during this focus.
        fn acceptsInput(self: *Self, e: Event) bool {
            if (!self.focused) return false;
            switch (e.kind) {
                c.TIDAL_PASTE_BEGIN => self.pasting = true,
                c.TIDAL_PASTE_BYTE => return self.pasting,
                c.TIDAL_PASTE_END => {
                    const active = self.pasting;
                    self.pasting = false;
                    return active;
                },
                c.TIDAL_MOUSE => {
                    const mask: u3 = switch (e.code) {
                        c.TIDAL_MOUSE_LEFT => 1,
                        c.TIDAL_MOUSE_MIDDLE => 2,
                        c.TIDAL_MOUSE_RIGHT => 4,
                        c.TIDAL_MOUSE_NONE => if (e.cp == c.TIDAL_MOUSE_RELEASE) 7 else {
                            if (e.cp == c.TIDAL_MOUSE_MOVE) self.pressed = 0;
                            return true;
                        },
                        else => return true,
                    };
                    if (e.cp == c.TIDAL_MOUSE_PRESS) {
                        self.pressed |= mask;
                    } else {
                        const owned = self.pressed & mask != 0;
                        if (e.cp == c.TIDAL_MOUSE_RELEASE) self.pressed &= ~mask;
                        return owned;
                    }
                },
                else => {},
            }
            return true;
        }

        /// Decode one terminal read, retaining split sequences between calls.
        pub fn feed(self: *Self, bytes: []const u8) !void {
            if (self.finished or bytes.len == 0) return;
            const track_targets = @hasDecl(c, "tidal_parser_begin_read") and @hasDecl(c, "tidal_parser_end_read");
            if (track_targets and c.tidal_parser_begin_read(self.parser, self.canvas.ctx) != 1) return error.ParserFailed;
            // A key in this read may have moved focus before a split paste opener.
            defer if (track_targets) {
                _ = c.tidal_parser_end_read(self.parser, self.canvas.ctx);
            };
            for (bytes) |byte| {
                if (self.finished) break;
                try self.decode(byte);
            }
        }

        /// Resolve a pending escape sequence after a simulated idle interval.
        pub fn timeout(self: *Self) !void {
            try self.decode(c.TIDAL_TIMEOUT);
        }

        fn decode(self: *Self, first: u32) !void {
            var action = first;
            var words: [6]u32 = undefined;
            while (!self.finished and c.tidal_parser_step(self.parser, action, &words) != 0) {
                try self.dispatch(.{ .event = Event.fromWords(words) });
                action = c.TIDAL_DRAIN;
            }
        }

        // Retire partial mouse input without resetting keys or bracketed paste.
        // Older ABI 1 headers omit the constant and their parsers ignore 258.
        fn retirePointer(self: *Self) void {
            self.parserControl(if (@hasDecl(c, "TIDAL_RETIRE_POINTER")) c.TIDAL_RETIRE_POINTER else 258);
        }

        fn parserControl(self: *Self, action: u32) void {
            var words: [6]u32 = undefined;
            _ = c.tidal_parser_step(self.parser, action, &words);
        }

        pub fn resize(self: *Self, w: u32, h: u32) !void {
            if (h > 8192) return error.ResizeFailed;
            const height = canvasHeight(h, self.inline_rows);
            if (w == self.canvas.w and height == self.canvas.h) {
                if (self.inline_rows == 0 or self.physical_height == h) return;
                // A change below the reserved rows can still move the prompt.
                self.canvas.invalidate();
            } else {
                try self.canvas.resize(w, height);
            }
            self.physical_height = h;
            self.retirePointer();
            self.dirty = true;
        }

        /// Draw and commit at most one frame. Returns whether draw ran.
        pub fn step(self: *Self) !bool {
            if (self.finished or !self.dirty) return false;
            errdefer self.finished = true;
            try self.model.draw(self.canvas);
            _ = if (self.inline_rows != 0) try self.canvas.renderInline() else try self.canvas.render();
            self.dirty = false;
            return true;
        }

        pub fn snapshot(self: Self, buf: []u8) ![]const u8 {
            return self.canvas.snapshot(buf);
        }

        pub fn snapshotSvgSize(self: Self, options: SvgOptions) !usize {
            return self.canvas.snapshotSvgSize(options);
        }

        pub fn snapshotSvg(self: Self, buf: []u8, options: SvgOptions) ![]const u8 {
            return self.canvas.snapshotSvg(buf, options);
        }
    };
}

/// A native multiline editor. Copies borrow the handle. Deinitialize once.
pub const TextArea = struct {
    handle: *c.tidal_textarea,
    max_bytes: u32,

    pub const limit = 1 << 20;
    pub const Result = enum { ignored, moved, edited, rejected };
    pub const State = struct {
        /// Zero-based document row and display column, independent of scrolling.
        row: usize,
        column: usize,
        line_count: usize,
        /// Half-open byte offsets into the current UTF-8 document.
        selection: struct { start: usize, end: usize },
    };

    /// Copies plain UTF-8 with tabs, LF or CRLF. Starts at the end.
    pub fn init(initial: []const u8, max_bytes: usize) !TextArea {
        try checkAbi();
        if (max_bytes == 0 or max_bytes > limit) return error.InvalidCapacity;
        if (initial.len > max_bytes) return error.TextTooLong;
        const handle = c.tidal_textarea_create(initial.ptr, @intCast(initial.len), @intCast(max_bytes)) orelse return error.TextAreaCreateFailed;
        return .{ .handle = handle, .max_bytes = @intCast(max_bytes) };
    }

    pub fn deinit(self: TextArea) void {
        c.tidal_textarea_destroy(self.handle);
    }

    /// Replace the document and reset selection, history and pending paste.
    pub fn set(self: TextArea, value: []const u8) !void {
        if (value.len > self.max_bytes) return error.TextTooLong;
        if (c.tidal_textarea_set(self.handle, value.ptr, @intCast(value.len)) != 1) return error.TextAreaSetFailed;
    }

    /// Replace the selection as one undoable edit. Empty input does nothing.
    pub fn insert(self: TextArea, value: []const u8) !void {
        if (value.len > self.max_bytes) return error.TextTooLong;
        if (c.tidal_textarea_insert(self.handle, value.ptr, @intCast(value.len)) != 1) return error.TextAreaInsertFailed;
    }

    /// Half-open UTF-8 byte offsets in either direction. A single caret
    /// snaps left. A selection expands to whole display glyphs and CRLF.
    pub fn selectBytes(self: TextArea, anchor: usize, cursor: usize) !void {
        if (anchor > self.max_bytes or cursor > self.max_bytes) return error.InvalidOffset;
        if (c.tidal_textarea_select(self.handle, @intCast(anchor), @intCast(cursor)) != 1) return error.InvalidOffset;
    }

    /// Zero-based row and cell column. Values past the end clamp.
    pub fn moveTo(self: TextArea, row: usize, column: usize, extend: bool) !void {
        const max = std.math.maxInt(u32);
        if (c.tidal_textarea_move_to(self.handle, @intCast(@min(row, max)), @intCast(@min(column, max)), @intFromBool(extend)) != 1)
            return error.TextAreaMoveFailed;
    }

    pub fn textLen(self: TextArea) !usize {
        const n = c.tidal_textarea_text(self.handle, null, 0);
        if (n > self.max_bytes) return error.TextAreaReadFailed;
        return n;
    }

    /// Copy without a terminator. A short buffer stays untouched.
    pub fn text(self: TextArea, buf: []u8) ![]const u8 {
        return self.read(buf, c.tidal_textarea_text);
    }

    pub const SubmissionState = enum(u32) { ready = 1, pending_paste = 2, rejected = 3 };

    /// Available before drawing. Older SDKs report null.
    pub fn submissionState(self: TextArea) ?SubmissionState {
        if (!@hasDecl(c, "tidal_textarea_submission_state")) return null;
        return std.enums.fromInt(SubmissionState, c.tidal_textarea_submission_state(self.handle));
    }

    /// Copy a ready document, including an empty one. Blocked reads leave buf untouched.
    pub fn submission(self: TextArea, buf: []u8) !?[]const u8 {
        if (!@hasDecl(c, "tidal_textarea_submission")) return error.SubmissionUnavailable;
        const n = c.tidal_textarea_submission(self.handle, buf.ptr, @intCast(@min(buf.len, self.max_bytes)));
        if (n == std.math.maxInt(u32)) return null;
        if (n > self.max_bytes) return error.TextAreaReadFailed;
        if (n > buf.len) return error.BufferTooSmall;
        return buf[0..n];
    }

    /// Accept the unchanged draft without submitting it. Never interrupts a paste.
    pub fn acknowledgeRejection(self: TextArea) !bool {
        if (!@hasDecl(c, "tidal_textarea_acknowledge_rejection")) return error.SubmissionUnavailable;
        return c.tidal_textarea_acknowledge_rejection(self.handle) == 1;
    }

    /// Copy only the selected bytes in document order.
    pub fn selected(self: TextArea, buf: []u8) ![]const u8 {
        return self.read(buf, c.tidal_textarea_selected);
    }

    fn read(self: TextArea, buf: []u8, comptime get: anytype) ![]const u8 {
        const n = get(self.handle, buf.ptr, @intCast(@min(buf.len, self.max_bytes)));
        if (n > self.max_bytes) return error.TextAreaReadFailed;
        if (n > buf.len) return error.BufferTooSmall;
        return buf[0..n];
    }

    pub fn state(self: TextArea) !State {
        var words: [5]u32 = undefined;
        if (c.tidal_textarea_state(self.handle, &words) != 1) return error.TextAreaStateFailed;
        return .{ .row = words[0], .column = words[1], .line_count = words[2], .selection = .{ .start = words[3], .end = words[4] } };
    }

    /// Send every event in order. Bracketed paste commits at the end only.
    /// A rejection is recoverable. Invalid events and native failures are errors.
    pub fn update(self: TextArea, event: Event) !Result {
        return editResult(c.tidal_textarea_event(self.handle, &event.words()));
    }

    /// Use instead of individual paste events for a fully buffered payload.
    /// Truncated input rejects the whole edit without reading the bytes.
    pub fn pasteBytes(self: TextArea, bytes: []const u8, truncated: bool) !Result {
        const discard = truncated or bytes.len > self.max_bytes;
        return editResult(c.tidal_textarea_paste(self.handle, bytes.ptr, if (discard) 0 else @intCast(bytes.len), @intFromBool(discard)));
    }

    fn editResult(result: u32) !Result {
        return switch (result) {
            c.TIDAL_EDIT_IGNORED => .ignored,
            c.TIDAL_EDIT_MOVED => .moved,
            c.TIDAL_EDIT_EDITED => .edited,
            c.TIDAL_EDIT_REJECTED => .rejected,
            else => error.TextAreaEventFailed,
        };
    }

    /// Same as Ctrl+Z. Returns false if no edit remains to undo.
    pub fn undo(self: TextArea) !bool {
        return try self.update(.{ .kind = c.TIDAL_KEY, .cp = 'z', .mods = c.TIDAL_CTRL }) == .edited;
    }

    /// Same as Ctrl+Y. Returns false if no edit remains to redo.
    pub fn redo(self: TextArea) !bool {
        return try self.update(.{ .kind = c.TIDAL_KEY, .cp = 'y', .mods = c.TIDAL_CTRL }) == .edited;
    }

    /// A focused visible caret anchors the full-screen terminal cursor for IMEs.
    /// Drawing unfocused cancels an incomplete paste.
    pub fn draw(self: TextArea, canvas: Canvas, area: c.tidal_rect, focused: bool, theme: ?*const c.tidal_theme) !void {
        if (c.tidal_textarea_draw(self.handle, canvas.ctx, &area, @intFromBool(focused), theme) != 1) return error.TextAreaDrawFailed;
    }
};

/// One-line rows backed by the caller's data. Stores no labels or per-item state.
pub const VirtualList = struct {
    len: usize = 0,
    index: usize = 0,
    first: usize = 0,
    area: c.tidal_rect = .{},
    painted: Range = .{},

    pub const Range = struct { start: usize = 0, end: usize = 0 };

    /// Borrowed for one paint callback. Text is clipped to the row's width.
    pub const Row = struct {
        canvas: Canvas,
        area: c.tidal_rect,

        pub fn text(self: Row, value: []const u8, style: Canvas.Style) !u32 {
            if (value.len > 1 << 20) return error.TextTooLong;
            return c.tidal_text(self.canvas.ctx, self.area.x, self.area.y, self.area.w, value.ptr, @intCast(value.len), style.fg, style.bg, style.attrs);
        }
    };

    pub fn init(len: usize) VirtualList {
        return .{ .len = len };
    }

    /// Also call after reordering to disable clicks until the next draw.
    pub fn setLen(self: *VirtualList, len: usize) void {
        self.painted = .{};
        self.len = len;
        _ = self.select(self.index);
    }

    pub fn selected(self: VirtualList) ?usize {
        return if (self.len == 0) null else self.index;
    }

    fn height(self: VirtualList) usize {
        return if (self.area.w == 0) 0 else self.area.h;
    }

    /// Clamp to a valid index and scroll just enough to reveal it.
    pub fn select(self: *VirtualList, index: usize) bool {
        const old = self.index;
        self.index = @min(index, self.len -| 1);
        const h = self.height();
        self.first = @min(self.first, self.index, self.len -| h);
        if (h != 0 and self.index - self.first >= h) self.first = self.index - h + 1;
        return old != self.index;
    }

    /// Half-open range for the current selection and last clipped viewport.
    pub fn visible(self: VirtualList) Range {
        if (self.height() == 0) return .{};
        return .{ .start = self.first, .end = @min(self.first +| self.height(), self.len) };
    }

    /// Return true on movement. The caller owns focus and activation.
    pub fn update(self: *VirtualList, e: Event) bool {
        if (self.len == 0 or e.mods != 0) return false;
        const i = self.index;
        const page = @max(1, self.height());
        if (e.kind == c.TIDAL_KEY) return self.select(switch (e.code) {
            c.TIDAL_KEY_UP => i -| 1,
            c.TIDAL_KEY_DOWN => i +| 1,
            c.TIDAL_KEY_HOME => 0,
            c.TIDAL_KEY_END => self.len - 1,
            c.TIDAL_KEY_PAGE_UP => i -| page,
            c.TIDAL_KEY_PAGE_DOWN => i +| page,
            else => return false,
        });
        const a = self.area;
        if (e.kind != c.TIDAL_MOUSE or e.cp != c.TIDAL_MOUSE_PRESS or
            e.x < a.x or e.x - a.x >= a.w or e.y < a.y or e.y - a.y >= a.h) return false;
        // A key may have scrolled the next frame before this click arrived.
        const range = self.painted;
        if (range.start == range.end) return false;
        const offset = e.y - a.y;
        return self.select(switch (e.code) {
            c.TIDAL_MOUSE_WHEEL_UP => i -| 3,
            c.TIDAL_MOUSE_WHEEL_DOWN => i +| 3,
            c.TIDAL_MOUSE_LEFT => if (offset < range.end - range.start) range.start + offset else return false,
            else => return false,
        });
    }

    /// Clear the background first. For each visible row call
    /// try paint(context, row, index, selected). Keep the list and grid size
    /// unchanged until draw returns. Errors disable pointer input until redraw.
    pub fn draw(self: *VirtualList, canvas: Canvas, area: c.tidal_rect, context: anytype, comptime paint: anytype) !void {
        self.painted = .{};
        self.area = .{
            .x = area.x,
            .y = area.y,
            .w = @min(area.w, canvas.w -| area.x),
            .h = @min(area.h, canvas.h -| area.y),
        };
        _ = self.select(self.index);
        const range = self.visible();
        var row = Row{ .canvas = canvas, .area = self.area };
        row.area.h = 1;
        for (range.start..range.end, 0..) |index, offset| {
            row.area.y = area.y + @as(u32, @intCast(offset));
            try paint(context, row, index, index == self.index);
        }
        self.painted = range;
    }
};
