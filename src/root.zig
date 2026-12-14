//! Tidal Kit. Import only what you use.
const core = @import("core.zig");
pub const Attrs = core.Attrs;
pub const Color = core.Color;
pub const color = @import("color.zig");
pub const Style = core.Style;
pub const StylePatch = core.StylePatch;
pub const Grid = core.Grid;
pub const Layer = core.Layer;
pub const History = @import("history.zig").History;
pub const snapshot = @import("snapshot.zig");
pub const Cell = core.Cell;
pub const Canvas = core.Canvas;
pub const Rect = core.Rect;
pub const width = core.width;
pub const mix = core.mix;
pub const unicode = @import("unicode.zig");
pub const grapheme = @import("grapheme.zig");
pub const input = @import("input.zig");
pub const terminal = @import("terminal.zig");
pub const Terminal = terminal.Terminal;
pub const renderer = @import("renderer.zig");
pub const Renderer = renderer.Renderer;
pub const LiveAction = renderer.LiveAction;
pub const LiveOutput = renderer.LiveOutput;
pub const widgets = @import("widgets.zig");
pub const design = @import("design.zig");
pub const workspace = @import("workspace.zig");
pub const inspection = @import("inspection.zig");
pub const hints = @import("hints.zig");
pub const form = @import("form.zig");
pub const graphics = @import("graphics.zig");
test {
    _ = core;
    _ = color;
    _ = @import("history.zig");
    _ = input;
    _ = terminal;
    _ = app;
    _ = renderer;
    _ = @import("live_test.zig");
    _ = widgets;
    _ = design;
    _ = workspace;
    _ = inspection;
    _ = hints;
    _ = form;
    _ = graphics;
    _ = unicode;
}
pub const app = @import("app.zig");
pub const run = app.run;
pub const layout = @import("layout.zig");
pub const Split = @import("split.zig");
pub const Slider = @import("slider.zig");
pub const Gesture = @import("gesture.zig");
test {
    _ = layout;
    _ = Split;
    _ = Slider;
    _ = Gesture;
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
pub const ansi = @import("ansi.zig");
pub const search = @import("casefold.zig");
pub const virtual = @import("virtual.zig");
pub const metrics = @import("metrics.zig");
test {
    _ = editor;
    _ = richtext;
    _ = ansi;
    _ = search;
    _ = virtual;
    _ = metrics;
}
pub const png = @import("png.zig");
pub const image = @import("image.zig");
pub const sixel = @import("sixel.zig");
test {
    _ = png;
    _ = image;
    _ = sixel;
}
pub const scene = @import("scene.zig");
test {
    _ = scene;
}
pub const raster = @import("raster.zig");
pub const Gradient = @import("gradient.zig");
pub const vector = @import("vector.zig");
pub const typeface = @import("typeface.zig");
pub const presenter = @import("presenter.zig");
pub const panes = @import("panes.zig");
pub const hybrid = @import("hybrid.zig");
pub const hint_pixels = @import("hint_pixels.zig");
test {
    _ = raster;
    _ = Gradient;
    _ = vector;
    _ = typeface;
    _ = presenter;
    _ = panes;
    _ = hybrid;
    _ = hint_pixels;
    _ = @import("pixel_ffi.zig");
}
pub const controls = @import("controls.zig");
test {
    _ = controls;
}
pub const Waker = @import("waker.zig");
pub const Mailbox = @import("mailbox.zig").Mailbox;
pub const TextArea = @import("textarea.zig");
pub const Document = @import("document.zig");
pub const Field = @import("field.zig");
pub const Picker = @import("picker.zig").Picker;
pub const MultiPicker = @import("multi_picker.zig");
pub const testing = @import("testing.zig");
pub const view = @import("view.zig");
pub const data = @import("data.zig");
pub const charts = @import("charts.zig");
pub const Scale = @import("scale.zig");
pub const Series = @import("series.zig");
pub const trace = @import("trace.zig");
pub const CommandPalette = @import("commands.zig").CommandPalette;
pub const DataGrid = @import("data_grid.zig");
pub const VirtualList = @import("virtual_list.zig");
pub const diff = @import("diff.zig");
pub const stream = @import("stream.zig");
test {
    _ = diff;
    _ = stream;
    _ = view;
    _ = data;
    _ = charts;
    _ = Scale;
    _ = Series;
    _ = grapheme;
    _ = trace;
    _ = CommandPalette;
    _ = DataGrid;
    _ = VirtualList;
    _ = @import("runtime.zig");
    _ = testing;
    _ = TextArea;
    _ = Document;
    _ = Field;
    _ = Picker;
    _ = MultiPicker;
    _ = Waker;
    _ = Mailbox;
}

pub const records = @import("records.zig");
test {
    _ = records;
}

pub const compare = @import("compare.zig");
test {
    _ = compare;
}
