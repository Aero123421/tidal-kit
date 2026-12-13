//! Stable, host-endian text geometry for C and Wasm.
const std = @import("std");
const builtin = @import("builtin");
const Document = @import("document.zig");
const ffi = @import("ffi.zig");
const draw = @import("abi_draw.zig");
const alloc = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);

const Range = extern struct {
    start: u32,
    end: u32,

    fn from(r: Document.Range) Range {
        return .{ .start = @intCast(r.start), .end = @intCast(r.end) };
    }
};

const Row = extern struct { start: u32, end: u32, next: u32 };
const Position = extern struct { row: u32, column: u32 };
const Hit = extern struct { start: u32, end: u32, tag: u32 };
const Span = extern struct {
    start: u32,
    end: u32,
    fg: u32,
    bg: u32,
    attrs: u32,
    tag: u32,

    fn decode(s: Span) ?Document.Span {
        if (s.fg > 0xffffff or s.bg > 0xffffff or s.attrs > 63) return null;
        return .{ .start = s.start, .end = s.end, .style = ffi.style(s.fg, s.bg, s.attrs), .tag = s.tag };
    }
};

fn wrapMode(wrap: u32) ?Document.Wrap {
    return switch (wrap) {
        0 => .word,
        1 => .glyph,
        else => null,
    };
}

export fn tidal_document_create(raw: ?[*]const u8, len: u32, width: u32, wrap: u32) ?*Document {
    const mode = wrapMode(wrap) orelse return null;
    if (len > Document.max_bytes) return null;
    const text = if (len == 0) "" else (raw orelse return null)[0..len];
    const doc = alloc.create(Document) catch return null;
    doc.* = Document.init(alloc, text, width, mode) catch {
        alloc.destroy(doc);
        return null;
    };
    return doc;
}

export fn tidal_document_destroy(handle: ?*Document) void {
    const doc = handle orelse return;
    doc.deinit();
    alloc.destroy(doc);
}

export fn tidal_document_data(handle: ?*const Document) ?[*]const u8 {
    const doc = handle orelse return null;
    return if (doc.text.len == 0) null else doc.text.ptr;
}

export fn tidal_document_rows(handle: ?*const Document) u32 {
    return @intCast((handle orelse return failed).rows());
}

export fn tidal_document_reflow(handle: ?*Document, width: u32, wrap: u32) u32 {
    const doc = handle orelse return failed;
    return @intCast(doc.reflow(width, wrapMode(wrap) orelse return failed) catch return failed);
}

export fn tidal_document_row(handle: ?*const Document, line: u32, out: ?*Row) u32 {
    const dest = out orelse return failed;
    const r = (handle orelse return failed).row(line) orelse return 0;
    dest.* = .{ .start = @intCast(r.start), .end = @intCast(r.end), .next = @intCast(r.next) };
    return 1;
}

export fn tidal_document_locate(handle: ?*const Document, offset: u32, out: ?*Position) u32 {
    const dest = out orelse return failed;
    const doc = handle orelse return failed;
    const p = (doc.locate(offset) catch return failed) orelse return 0;
    dest.* = .{ .row = @intCast(p.row), .column = @intCast(p.column) };
    return 1;
}

export fn tidal_document_hit(handle: ?*const Document, column: u32, line: u32, out: ?*Hit) u32 {
    const dest = out orelse return failed;
    const h = (handle orelse return failed).hit(column, line) orelse return 0;
    dest.* = .{ .start = @intCast(h.start), .end = @intCast(h.end), .tag = h.tag };
    return 1;
}

export fn tidal_document_set_spans(handle: ?*Document, source: ?[*]const Span, count: u32) u32 {
    const doc = handle orelse return 0;
    if (count > Document.max_spans) return 0;
    const input = if (count == 0) &.{} else (source orelse return 0)[0..count];
    const spans = alloc.alloc(Document.Span, count) catch return 0;
    var owned = true;
    defer if (owned) alloc.free(spans);
    for (input, spans) |s, *dest| dest.* = s.decode() orelse return 0;
    doc.adoptSpans(spans) catch return 0;
    owned = false;
    return 1;
}

export fn tidal_document_selection(handle: ?*const Document, anchor: u32, cursor: u32, out: ?*Range) u32 {
    const doc = handle orelse return 0;
    const dest = out orelse return 0;
    dest.* = Range.from(doc.selection(anchor, cursor) catch return 0);
    return 1;
}

export fn tidal_document_find(handle: ?*const Document, raw: ?[*]const u8, len: u32, from: u32, out: ?[*]Range, capacity: u32) u32 {
    const doc = handle orelse return failed;
    if (len > @import("casefold.zig").Pattern.capacity or capacity > 4096) return failed;
    const query = if (len == 0) "" else (raw orelse return failed)[0..len];
    var it = doc.matches(query, from) catch return failed;
    if (capacity == 0) return 0;
    const dest = out orelse return failed;
    var count: u32 = 0;
    while (count < capacity) : (count += 1)
        dest[count] = Range.from(it.next() orelse break);
    return count;
}

export fn tidal_document_draw(handle: ?*const Document, ctx: ?*ffi.Context, area: ?*const draw.Rect, first: u32, fg: u32, bg: u32, attrs: u32, highlight: ?*const Span) u32 {
    const doc = handle orelse return failed;
    const c = draw.canvas(ctx, area) orelse return failed;
    if (fg > 0xffffff or bg > 0xffffff or attrs > 63) return failed;
    return @intCast(doc.draw(c, first, .{
        .style = ffi.style(fg, bg, attrs),
        .highlight = if (highlight) |s| s.decode() orelse return failed else null,
    }) catch return failed);
}

test "document ABI checks storage and scalar boundaries before changing outputs" {
    const t = std.testing;
    try t.expect(tidal_document_create(null, 1, 1, 0) == null);
    try t.expect(tidal_document_create("a", Document.max_bytes + 1, 1, 0) == null);
    try t.expect(tidal_document_create("\x80", 1, 1, 0) == null);
    try t.expect(tidal_document_create("", 0, 1, 2) == null);
    const doc = tidal_document_create("海abc", 6, 3, 0) orelse return error.OutOfMemory;
    defer tidal_document_destroy(doc);
    try t.expectEqual(2, tidal_document_rows(doc));
    try t.expectEqual(failed, tidal_document_rows(null));
    const saved = tidal_document_data(doc).?;
    try t.expectEqual(failed, tidal_document_reflow(doc, 3, 2));
    try t.expectEqual(failed, tidal_document_reflow(doc, 8193, 0));
    var p = Position{ .row = 7, .column = 8 };
    try t.expectEqual(failed, tidal_document_locate(doc, 1, &p));
    try t.expectEqual(2, tidal_document_rows(doc));
    try t.expectEqual(7, p.row);
    var r: Row = undefined;
    try t.expectEqual(1, tidal_document_row(doc, 0, &r));
    try t.expectEqual(0, tidal_document_row(doc, failed, &r));
    try t.expectEqual(4, r.end);
    try t.expectEqual(failed, tidal_document_row(doc, 1, null));

    var ranges = [_]Range{.{ .start = 8, .end = 9 }};
    try t.expectEqual(failed, tidal_document_find(doc, "a", 1, 0, &ranges, 4097));
    try t.expectEqual(failed, tidal_document_find(doc, "a", 513, 0, &ranges, 1));
    try t.expectEqual(failed, tidal_document_find(doc, "a", 1, 1, &ranges, 1));
    try t.expectEqual(failed, tidal_document_find(doc, null, 1, 0, &ranges, 1));
    try t.expectEqual(failed, tidal_document_find(doc, "a", 1, 0, null, 1));
    try t.expectEqual(0, tidal_document_find(doc, null, 0, 0, null, 0));
    try t.expectEqual(0, tidal_document_selection(doc, 1, 3, &ranges[0]));
    try t.expectEqual(8, ranges[0].start);
    try t.expectEqual(1, tidal_document_find(doc, "A", 1, 0, &ranges, 1));
    try t.expectEqual(3, ranges[0].start);
    try t.expectEqual(1, tidal_document_reflow(doc, 8, 1));
    try t.expectEqualStrings("海abc", saved[0..6]);
    try t.expectEqual(0, tidal_document_reflow(doc, 0, 0));
    try t.expectEqual(0, tidal_document_locate(doc, 3, &p));
    try t.expectEqual(8, p.column);
}

test "document ABI rejects malformed styles atomically including expired highlights" {
    const t = std.testing;
    const doc = tidal_document_create("海!", 4, 3, 0) orelse return error.OutOfMemory;
    defer tidal_document_destroy(doc);
    var ctx = ffi.Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 3, 1),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    defer ctx.output.deinit();
    const area = draw.Rect{ .x = 0, .y = 0, .w = 3, .h = 1 };
    var spans = [_]Span{.{ .start = 0, .end = 3, .fg = 1, .bg = 2, .attrs = 1, .tag = failed }};
    try t.expectEqual(1, tidal_document_set_spans(doc, &spans, 1));
    try t.expectEqual(0, tidal_document_set_spans(doc, null, 1));
    try t.expectEqual(0, tidal_document_set_spans(doc, &spans, 65537));
    spans[0].attrs = 64;
    try t.expectEqual(0, tidal_document_set_spans(doc, &spans, 1));
    try t.expectEqual(failed, tidal_document_draw(doc, &ctx, &area, 0, 1, 2, 0, &spans[0]));
    spans[0].attrs = 0;
    spans[0].end = 2;
    try t.expectEqual(0, tidal_document_set_spans(doc, &spans, 1));
    try t.expectEqual(failed, tidal_document_draw(doc, &ctx, &area, 0, 1, 2, 0, &spans[0]));
    try t.expectEqual(failed, tidal_document_draw(doc, &ctx, &area, 0, failed, 2, 0, null));
    try t.expectEqual(' ', ctx.renderer.canvas().get(0, 0).cp);
    var result: Hit = undefined;
    try t.expectEqual(1, tidal_document_hit(doc, 1, 0, &result));
    try t.expectEqual(0, tidal_document_hit(doc, 1, failed, &result));
    try t.expectEqual(failed, result.tag);
    try t.expectEqual(1, tidal_document_draw(doc, &ctx, &area, 0, 10, 20, 0, null));
    try t.expectEqual(1, ctx.renderer.canvas().get(1, 0).style.fg);
    try t.expectEqual(10, ctx.renderer.canvas().get(2, 0).style.fg);
    try t.expectEqual(1, tidal_document_set_spans(doc, null, 0));
}
