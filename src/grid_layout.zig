//! A data-grid viewport in absolute terminal coordinates. The layout is
//! bounded by the number of columns, independent of the record count.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const Rect = core.Rect;
pub const max_columns = 256;

pub const Span = struct {
    column: usize,
    x: usize,
    width: usize,
    separator: ?usize,

    pub fn contains(self: Span, x: usize) bool {
        return x >= self.x and x - self.x < self.width;
    }
};

/// The spans borrow the controller until its next begin. A frame maps
/// logical rows and columns to absolute cells. End is exclusive.
pub const Frame = struct {
    ticket: u32,
    bounds: Rect,
    header: Rect,
    body: Rect,
    track: Rect,
    thumb: Rect,
    first: usize,
    end: usize,
    frozen: usize,
    spans: []const Span,

    pub fn column(self: Frame, index: usize) ?Span {
        if (index < self.frozen) return self.spans[index];
        if (self.spans.len == self.frozen) return null;
        const left = self.spans[self.frozen].column;
        if (index < left or index - left >= self.spans.len - self.frozen) return null;
        return self.spans[self.frozen + (index - left)];
    }

    /// A null row asks for the header. Off-screen cells return null.
    pub fn cell(self: Frame, row: ?usize, index: usize) ?Rect {
        const span = self.column(index) orelse return null;
        const y = if (row) |i| blk: {
            if (i < self.first or i >= self.end) return null;
            break :blk self.body.y + (i - self.first);
        } else if (self.header.h != 0) self.header.y else return null;
        return .{ .x = span.x, .y = y, .w = span.width, .h = 1 };
    }

    pub fn at(self: Frame, x: usize) ?usize {
        for (self.spans) |span| if (span.contains(x)) return span.column;
        return null;
    }
};

/// Stores logical scroll positions independently of the last paint.
pub const Scroll = struct {
    first: usize = 0,
    left: usize = 0,
};

pub const Layout = struct {
    bounds: Rect = .{},
    header: Rect = .{},
    body: Rect = .{},
    track: Rect = .{},
    thumb: Rect = .{},
    first: usize = 0,
    end: usize = 0,
    count: usize = 0,
    frozen: usize = 0,
    columns: [max_columns]Span = undefined,

    pub fn frame(self: *const Layout, ticket: u32) Frame {
        return .{
            .ticket = ticket,
            .bounds = self.bounds,
            .header = self.header,
            .body = self.body,
            .track = self.track,
            .thumb = self.thumb,
            .first = self.first,
            .end = self.end,
            .frozen = self.frozen,
            .spans = self.columns[0..self.count],
        };
    }

    pub fn compute(self: *Layout, area: Rect, rows: usize, widths: []const u16, frozen: usize, row: usize, column: usize, scroll: *Scroll) void {
        self.* = .{ .bounds = area };
        if (area.w == 0 or area.h == 0) return;
        const head: usize = @intFromBool(area.h >= 2 or rows == 0);
        const height = area.h - head;
        const bar = height != 0 and rows > height and area.w >= 3;
        const width = area.w - @as(usize, @intFromBool(bar));
        self.header = .{ .x = area.x, .y = area.y, .w = width, .h = head };
        self.body = .{ .x = area.x, .y = area.y + head, .w = width, .h = height };
        var selection = widgets.Selection{ .index = row, .first = scroll.first };
        selection.fit(rows, height);
        self.first = selection.first;
        self.end = self.first + @min(rows - self.first, height);
        scroll.first = self.first;
        if (bar) {
            const metrics = widgets.Scrollbar.init(rows, height, self.first).?;
            self.track = .{ .x = area.x + width, .y = self.body.y, .w = 1, .h = height };
            self.thumb = .{ .x = self.track.x, .y = self.body.y + metrics.top, .w = 1, .h = metrics.thumb };
        }

        // Keep the longest complete frozen prefix that leaves room for
        // the active column. Reduce it temporarily in cramped layouts.
        const active = @min(width, widths[column]);
        var remaining = width;
        for (widths[0..frozen], 0..) |w, i| {
            const after: usize = if (i < column) 1 + active else 0;
            if (remaining < w + after) break;
            self.append(i, w, &remaining);
            self.frozen += 1;
        }
        if (remaining == 0 or self.frozen == widths.len) return;

        // Starting from the last scroll position, move the viewport just
        // enough to reveal the cursor. Fill unused space after a grow.
        var left = std.math.clamp(scroll.left, self.frozen, widths.len - 1);
        if (column >= self.frozen) {
            left = @min(left, column);
            var need = units(widths[left .. column + 1]) - 1;
            while (left < column and need > remaining) : (left += 1)
                need -= @as(usize, widths[left]) + 1;
        }
        if (left > self.frozen) {
            var need = units(widths[left..]) - 1;
            while (left > self.frozen and need + widths[left - 1] + 1 <= remaining) {
                left -= 1;
                need += @as(usize, widths[left]) + 1;
            }
        }
        scroll.left = left;
        for (widths[left..], left..) |w, i| {
            if (remaining == 0) break;
            self.append(i, w, &remaining);
        }
    }

    fn units(widths: []const u16) usize {
        var n: usize = 0;
        for (widths) |w| n += @as(usize, w) + 1;
        return n;
    }

    fn append(self: *Layout, index: usize, requested: u16, remaining: *usize) void {
        const x = self.body.x + (self.body.w - remaining.*);
        const width = @min(remaining.*, requested);
        remaining.* -= width;
        const separator: ?usize = if (remaining.* != 0) x + width else null;
        if (separator != null) remaining.* -= 1;
        self.columns[self.count] = .{ .column = index, .x = x, .width = width, .separator = separator };
        self.count += 1;
    }
};
