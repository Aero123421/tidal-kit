//! One labelled, single-row control. Layout needs no grid. Drawing paints
//! only the surrounding text, leaving the input and its cursor to the caller.
const std = @import("std");
const core = @import("core.zig");
const uni = @import("unicode.zig");
const widgets = @import("widgets.zig");
const Rect = core.Rect;
const Text = []const u8;

pub const Status = enum(u32) {
    normal,
    pending,
    valid,
    invalid,

    pub fn glyph(status: Status) ?u21 {
        return switch (status) {
            .normal => null,
            .pending => '~',
            .valid => '+',
            .invalid => '!',
        };
    }
};

pub const Layout = struct {
    /// Local cells within the row. Empty rectangles have zero width.
    label: Rect = .{},
    input: Rect = .{},
    message: Rect = .{},
    marker: Rect = .{},
    /// Rows requested at this width, even if the caller offered fewer.
    height: usize = 0,
    /// True when the caption appears above the input.
    stacked: bool = false,
    label_clipped: bool = false,
    message_clipped: bool = false,
};

pub const Row = struct {
    label: Text,
    message: Text = "",
    status: Status = .normal,
    /// Minimum caption width for aligned rows. A longer label takes its
    /// actual width. The gap before the input occupies three more cells.
    label_width: usize = 0,
    /// Stack when less room would remain for the input. Zero selects 12.
    min_input: usize = 12,
    /// Keep input geometry stable as status and message change.
    reserve_message: bool = false,

    pub fn height(row: Row, width: usize) usize {
        return row.layout(width, 0).height;
    }

    /// Prefer a full input to a broken label. On two rows a short stacked
    /// label can share its line with a message. On one row the label shrinks
    /// first. A status marker never takes either of the last two input cells.
    pub fn layout(row: Row, width: usize, rows: usize) Layout {
        const spaced = row.reserve_message or row.message.len != 0;
        const marked = row.reserve_message or row.status != .normal;
        const minimum = if (row.min_input == 0) 12 else row.min_input;
        const fit = uni.fitPrefix(row.label, width, false);
        const label_width = @max(row.label_width, fit.cells);
        const labelled = row.label.len != 0 or row.label_width != 0;
        const room = width -| minimum -| 3;
        const stack = labelled and (label_width > room or fit.bytes != row.label.len);
        var result = Layout{
            .height = if (width == 0) 0 else 1 + @as(usize, @intFromBool(stack)) + @as(usize, @intFromBool(spaced)),
            .label_clipped = row.label.len != 0,
            .message_clipped = row.message.len != 0,
        };
        if (width == 0 or rows == 0) return result;

        result.stacked = stack and rows >= 2;
        const y: usize = @intFromBool(result.stacked);
        const gutter = if (marked) @min(width -| 2, 2) else 0;
        if (result.stacked) {
            result.label = line(gutter, 0, width - gutter);
            result.input = line(0, 1, width);
            if (spaced and rows == 2 and fit.bytes == row.label.len) {
                // The caption has priority. Only share a line when the
                // complete caption and a two-cell separator fit.
                const start = gutter +| fit.cells +| 2;
                if (start < width) {
                    result.label.w = fit.cells;
                    result.message = line(start, 0, width - start);
                }
            }
        } else if (labelled and room != 0) {
            const n = @min(room, label_width);
            result.label = line(0, 0, n);
            result.input = line(n + 3, 0, width - n - 3);
        } else {
            result.input = line(gutter, 0, width - gutter);
        }
        if (row.status != .normal and (gutter > 0 or result.input.x >= 2)) {
            result.marker = line(result.input.x -| 2, 0, 1);
        }
        if (spaced and rows > y + 1) result.message = line(result.input.x, y + 1, result.input.w);
        result.label_clipped = fit.bytes != row.label.len or fit.cells > result.label.w;
        result.message_clipped = uni.fitPrefix(row.message, result.message.w, false).bytes != row.message.len;
        return result;
    }

    /// Paint caption, status and supporting text. The caller owns the
    /// input row and any unused rows below this layout. All rectangles
    /// remain local, including when the canvas is a nested view.
    pub fn draw(row: Row, c: core.Canvas, theme: widgets.Theme) Layout {
        const parts = row.layout(c.w, c.h);
        if (parts.input.w == 0) return parts;
        const prefix = if (parts.stacked) c.w else parts.input.x;
        if (prefix > 0) c.view(line(0, 0, prefix)).clear(theme.normal());
        if (parts.message.h != 0 and parts.message.y != 0)
            c.view(line(0, parts.message.y, c.w)).clear(theme.normal());
        widgets.label(c.view(parts.label), row.label, .left, theme.normal());
        const urgent = row.status == .invalid;
        if (parts.marker.w != 0) {
            c.put(parts.marker.x, parts.marker.y, row.status.glyph().?, .{
                .fg = theme.accent,
                .bg = theme.bg,
                .attrs = .{ .bold = true, .reverse = urgent },
            });
        }
        widgets.label(c.view(parts.message), row.message, .left, .{
            .fg = if (urgent) theme.accent else theme.muted,
            .bg = theme.bg,
            .attrs = .{ .bold = urgent },
        });
        return parts;
    }
};

fn line(x: usize, y: usize, w: usize) Rect {
    return if (w == 0) .{} else .{ .x = x, .y = y, .w = w, .h = 1 };
}

test {
    _ = @import("form_test.zig");
}
