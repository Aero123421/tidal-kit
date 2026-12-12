//! Tidal Kit. Import only what you use.
const core = @import("core.zig");
pub const Attrs = core.Attrs;
pub const Color = core.Color;
pub const Style = core.Style;
pub const Grid = core.Grid;
pub const snapshot = @import("snapshot.zig");
pub const Cell = core.Cell;
pub const Canvas = core.Canvas;
pub const Rect = core.Rect;
pub const width = core.width;
pub const mix = core.mix;
pub const unicode = @import("unicode.zig");
pub const input = @import("input.zig");
pub const terminal = @import("terminal.zig");
pub const Terminal = terminal.Terminal;
pub const renderer = @import("renderer.zig");
pub const Renderer = renderer.Renderer;
pub const widgets = @import("widgets.zig");
pub const graphics = @import("graphics.zig");
test {
    _ = core;
    _ = input;
    _ = terminal;
    _ = app;
    _ = renderer;
    _ = widgets;
    _ = graphics;
    _ = unicode;
}
pub const app = @import("app.zig");
pub const run = app.run;
pub const layout = @import("layout.zig");
test {
    _ = layout;
    _ = @import("ffi.zig");
}
pub const motion = @import("motion.zig");
pub const interaction = @import("interaction.zig");
test {
    _ = motion;
    _ = interaction;
}

pub const editor = @import("editor.zig");
pub const richtext = @import("richtext.zig");
pub const virtual = @import("virtual.zig");
pub const metrics = @import("metrics.zig");
test {
    _ = editor;
    _ = richtext;
    _ = virtual;
    _ = metrics;
}
pub const png = @import("png.zig");
pub const image = @import("image.zig");
test {
    _ = png;
    _ = image;
}
pub const scene = @import("scene.zig");
test {
    _ = scene;
}
pub const raster = @import("raster.zig");
pub const vector = @import("vector.zig");
pub const typeface = @import("typeface.zig");
pub const presenter = @import("presenter.zig");
pub const hybrid = @import("hybrid.zig");
test {
    _ = raster;
    _ = vector;
    _ = typeface;
    _ = presenter;
    _ = hybrid;
    _ = @import("pixel_ffi.zig");
}
pub const controls = @import("controls.zig");
test {
    _ = controls;
}
