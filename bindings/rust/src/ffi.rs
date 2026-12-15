//! Private declarations for the subset of include/tidal.h used by this crate.
//! Use the matching library from this release (ABI 1 including snapshot).
use super::{
    Bar, Bezier, Brush, DocumentHit, DocumentPosition, DocumentRange, DocumentRow, DocumentSpan,
    FlowItem, FocusRegion, GridSpan, GuidePosition, HintGuideLayout, PaneMap, Plot, PopupOptions,
    Rect, Scale, SeriesPoint, Split, Style, Theme, TracePlot, TrackSpec, Transition,
};
use std::ffi::c_void;

#[repr(C)]
#[derive(Default)]
pub struct Frame {
    pub seconds: f64,
    pub focused: u32,
    pub reduced_motion: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct TextFit {
    pub bytes: u32,
    pub cells: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct ExcerptResult {
    pub start: u32,
    pub end: u32,
    pub hit_start: u32,
    pub hit_end: u32,
    pub highlight_start: u32,
    pub highlight_end: u32,
    pub cells: u32,
    pub leading: u32,
    pub trailing: u32,
    pub full_hit: u32,
}

#[repr(C)]
pub struct Track {
    pub kind: u32,
    pub value: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct Arrangement {
    pub fits: u32,
    pub shown: u32,
    pub gap: u32,
    pub spare: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct FlowResult {
    pub height: u32,
    pub lines: u32,
    pub shown: u32,
    pub row_gap: u32,
}

#[repr(C)]
pub struct TileOptions {
    pub min_width: u32,
    pub min_height: u32,
    pub gap_x: u32,
    pub gap_y: u32,
    pub max_columns: u32,
    pub max_rows: u32,
}

#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Tiles {
    pub area: Rect,
    pub count: u32,
    pub first: u32,
    pub end: u32,
    pub columns: u32,
    pub rows: u32,
    pub gap_x: u32,
    pub gap_y: u32,
}

#[repr(C)]
#[derive(Clone, Default)]
pub struct Gesture {
    area: Rect,
    repeat_ms: u32,
    slop_px: u32,
    pub held: u32,
    pub dragging: u32,
    pub clicks: u32,
    reserved: [u32; 11],
}

#[repr(C)]
#[derive(Clone, Default)]
pub struct Slider {
    area: Rect,
    pub maximum: u32,
    pub value: u32,
    pub page: u32,
    axis: u32,
    pub dragging: u32,
    reserved: [u32; 3],
}

#[repr(C)]
pub struct DiffRow {
    pub text: *const u8,
    pub path: *const u8,
    pub text_len: u32,
    pub path_len: u32,
    pub kind: u32,
    pub hunk: u32,
    pub old_line: u32,
    pub new_line: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct DiffInfo {
    pub files: u32,
    pub hunks: u32,
    pub additions: u32,
    pub deletions: u32,
    pub rows: u32,
    pub selected: u32,
    pub hunk: u32,
    pub split: u32,
    pub offset: u32,
}

pub type Context = *mut c_void;

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct PartPatch {
    pub part: u32,
    pub fg: u32,
    pub bg: u32,
    pub opacity: u32,
    pub add: u32,
    pub remove: u32,
}

#[repr(C)]
pub struct System {
    pub density: u32,
    pub flags: u32,
    pub theme: Theme,
    pub inset_cells: u32,
    pub gap_cells: u32,
    pub styles: *const PartPatch,
    pub count: u32,
}

#[repr(C)]
pub struct WorkspaceOptions {
    pub breakpoint: u32,
    pub minimum: u32,
    pub maximum: u32,
    pub percent: u32,
    pub detail_only: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct Workspace {
    pub list: Rect,
    pub detail: Rect,
    pub has_detail: u32,
}

#[repr(C)]
pub struct Heading {
    pub title: *const u8,
    pub title_len: u32,
    pub context: *const u8,
    pub context_len: u32,
    pub meta: *const u8,
    pub meta_len: u32,
    pub inset: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct StatusFact {
    pub text: *const u8,
    pub text_len: u32,
    pub short_text: *const u8,
    pub short_len: u32,
    pub part: u32,
    pub priority: u32,
    pub trailing: u32,
    pub reserve_cells: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct StatusSlot {
    pub bounds: Rect,
    pub form: u32,
}

#[repr(C)]
pub struct Row {
    pub label: *const u8,
    pub label_len: u32,
    pub meta: *const u8,
    pub meta_len: u32,
    pub state: u32,
    pub strong: u32,
    pub minimum: u32,
    pub match_start: u32,
    pub match_end: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct RowLayout {
    pub label: Rect,
    pub meta: Rect,
    pub label_cells: u32,
    pub clipped: u32,
}

#[repr(C)]
pub struct FormOptions {
    pub label_width: u32,
    pub min_input: u32,
    pub status: u32,
    pub reserve_message: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct FormLayout {
    pub label: Rect,
    pub input: Rect,
    pub message: Rect,
    pub marker: Rect,
    pub height: u32,
    pub stacked: u32,
    pub label_clipped: u32,
    pub message_clipped: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Hint {
    pub key: *const u8,
    pub key_len: u32,
    pub label: *const u8,
    pub label_len: u32,
    pub compact: *const u8,
    pub compact_len: u32,
    pub priority: u32,
}

#[repr(C)]
pub struct HintGuideOptions {
    pub first: GuidePosition,
    pub gap: u32,
    pub min_label: u32,
    pub disabled_lo: u32,
    pub disabled_hi: u32,
}

#[repr(C)]
pub struct HintBarOptions {
    pub variant: u32,
    pub alignment: u32,
    pub gap: u32,
    pub padding: u32,
    pub wrap: u32,
    pub hovered: u32,
    pub selected: u32,
    pub focused: u32,
    pub pressed: u32,
    pub disabled_lo: u32,
    pub disabled_hi: u32,
    pub overrides: u32,
    pub key: Style,
    pub label: Style,
    pub surface: Style,
    pub divider: Style,
    pub primary: u32,
    pub trailing: u32,
    pub separator: *const u8,
    pub separator_len: u32,
    pub reserve: *const u32,
    pub reserve_len: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct HintPlacement {
    pub bounds: Rect,
    pub cap: Rect,
    pub key: Rect,
    pub label: Rect,
    pub separator: Rect,
    pub compact: u32,
    pub disabled: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct HintBarLayout {
    pub frame: Rect,
    pub variant: u32,
    pub gap: u32,
    pub padding: u32,
    pub background: u32,
}

#[repr(C)]
pub struct HintStyle {
    pub gap: u32,
    pub alignment: u32,
    pub pressed: u32,
    pub key_fg: u32,
    pub key_bg: u32,
    pub key_attrs: u32,
    pub label_fg: u32,
    pub label_bg: u32,
    pub label_attrs: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct HintSpan {
    pub x: u32,
    pub width: u32,
    pub compact: u32,
}

#[repr(C)]
pub struct BarOptions {
    pub selected: u32,
    pub logarithmic: u32,
    pub monochrome: u32,
}

#[repr(C)]
pub struct TraceOptions {
    pub fg: u32,
    pub bg: u32,
    pub attrs: u32,
    pub selected_fg: u32,
    pub selected_bg: u32,
    pub selected_attrs: u32,
    pub first: u32,
    pub end: u32,
    pub has_extent: u32,
    pub min: f32,
    pub max: f32,
}

#[repr(C)]
#[derive(Default)]
pub struct BarRange {
    pub first: u32,
    pub end: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct Popup {
    pub area: Rect,
    pub side: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct FocusResult {
    pub target: u32,
    pub focused: u32,
    pub captured: u32,
    pub consumed: u32,
    pub inside: u32,
    pub x: u32,
    pub y: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct ImageMetrics {
    pub width: u32,
    pub height: u32,
    pub raster_width: u32,
    pub raster_height: u32,
    pub kind: u32,
}

#[cfg(feature = "pixels")]
#[repr(C)]
#[derive(Default)]
pub struct OverlayMetrics {
    pub width: u32,
    pub height: u32,
    pub cell_w: u32,
    pub cell_h: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct GridState {
    pub rows: u32,
    pub columns: u32,
    pub frozen: u32,
    pub row: u32,
    pub column: u32,
    pub row_start: u32,
    pub row_end: u32,
    pub column_start: u32,
    pub column_end: u32,
    pub sort_column: u32,
    pub order: u32,
    pub dragging: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct GridEffect {
    pub row: u32,
    pub column: u32,
    pub value: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct GridFrame {
    pub ticket: u32,
    pub first: u32,
    pub end: u32,
    pub count: u32,
    pub frozen: u32,
    pub header: Rect,
    pub body: Rect,
    pub track: Rect,
    pub thumb: Rect,
}

extern "C" {
    pub fn tidal_tiles_layout(
        bounds: *const Rect,
        count: u32,
        options: *const TileOptions,
        first: u32,
        reveal: u32,
        out: *mut Tiles,
    ) -> u32;
    pub fn tidal_tiles_rect(tiles: *const Tiles, index: u32, out: *mut Rect) -> u32;
    pub fn tidal_tiles_hit(tiles: *const Tiles, x: u32, y: u32) -> u32;
    pub fn tidal_tiles_step(tiles: *const Tiles, index: u32, code: u32) -> u32;
    pub fn tidal_form_row(
        ctx: Context,
        area: *const Rect,
        label: *const u8,
        label_len: u32,
        message: *const u8,
        message_len: u32,
        options: *const FormOptions,
        theme: *const Theme,
        out: *mut FormLayout,
    ) -> u32;
    pub fn tidal_theme_preset(preset: u32, out: *mut Theme) -> u32;
    pub fn tidal_design_style(theme: *const Theme, role: u32, state: u32, out: *mut Style) -> u32;
    pub fn tidal_system_style(system: *const System, part: u32, state: u32, out: *mut Style)
        -> u32;
    pub fn tidal_system_spacing(system: *const System, width: u32, out: *mut u32) -> u32;
    pub fn tidal_workspace_split(
        area: *const Rect,
        system: *const System,
        options: *const WorkspaceOptions,
        out: *mut Workspace,
    ) -> u32;
    pub fn tidal_workspace_panel(
        ctx: Context,
        area: *const Rect,
        system: *const System,
        title: *const u8,
        title_len: u32,
        inside: *mut Rect,
    ) -> u32;
    pub fn tidal_workspace_heading(
        ctx: Context,
        area: *const Rect,
        system: *const System,
        heading: *const Heading,
    ) -> u32;
    pub fn tidal_workspace_status(
        ctx: Context,
        area: *const Rect,
        system: *const System,
        facts: *const StatusFact,
        count: u32,
        out: *mut StatusSlot,
    ) -> u32;
    pub fn tidal_workspace_row(
        ctx: Context,
        area: *const Rect,
        system: *const System,
        row: *const Row,
        out: *mut RowLayout,
    ) -> u32;
    pub fn tidal_hint_guide(
        ctx: Context,
        area: *const Rect,
        system: *const System,
        items: *const Hint,
        count: u32,
        options: *const HintGuideOptions,
        out: *mut HintGuideLayout,
    ) -> u32;
    pub fn tidal_hint_bar(
        ctx: Context,
        area: *const Rect,
        items: *const Hint,
        count: u32,
        options: *const HintBarOptions,
        theme: *const Theme,
        slots: *mut HintPlacement,
        out: *mut HintBarLayout,
    ) -> u32;
    pub fn tidal_hints(
        ctx: Context,
        area: *const Rect,
        items: *const Hint,
        count: u32,
        style: *const HintStyle,
        out: *mut HintSpan,
    ) -> u32;
    pub fn tidal_grid_create(rows: u32, widths: *const u32, columns: u32, frozen: u32) -> Context;
    pub fn tidal_grid_destroy(grid: Context);
    pub fn tidal_grid_set_rows(grid: Context, rows: u32) -> u32;
    pub fn tidal_grid_append_rows(grid: Context, additional: u32) -> u32;
    pub fn tidal_grid_cancel_drag(grid: Context) -> u32;
    pub fn tidal_grid_freeze(grid: Context, frozen: u32) -> u32;
    pub fn tidal_grid_select(grid: Context, row: u32, column: u32, extend: u32) -> u32;
    pub fn tidal_grid_set_sort(grid: Context, column: u32, order: u32) -> u32;
    pub fn tidal_grid_set_width(grid: Context, column: u32, width: u32) -> u32;
    pub fn tidal_grid_width(grid: *const c_void, column: u32) -> u32;
    pub fn tidal_grid_get_state(grid: *const c_void, out: *mut GridState) -> u32;
    pub fn tidal_grid_cursor_bounds(grid: *const c_void, out: *mut Rect) -> u32;
    pub fn tidal_grid_event(grid: Context, words: *const [u32; 6], out: *mut GridEffect) -> u32;
    pub fn tidal_grid_begin(
        grid: Context,
        ctx: Context,
        area: *const Rect,
        frame: *mut GridFrame,
        spans: *mut GridSpan,
        capacity: u32,
    ) -> u32;
    pub fn tidal_grid_commit(grid: Context, ticket: u32) -> u32;
    pub fn tidal_grid_paint(
        grid: Context,
        ctx: Context,
        ticket: u32,
        data: *const u8,
        length: u32,
        offsets: *const u32,
        count: u32,
        alignments: *const u32,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    #[cfg(feature = "pixels")]
    pub fn tidal_overlay_size(ctx: Context, area: *const Rect, out: *mut OverlayMetrics) -> u32;
    #[cfg(feature = "pixels")]
    pub fn tidal_overlay_rgb(
        ctx: Context,
        area: *const Rect,
        data: *const u8,
        len: u32,
        width: u32,
        height: u32,
        background: u32,
    ) -> u32;
    pub fn tidal_measure_image(
        ctx: Context,
        x: u32,
        y: u32,
        w: u32,
        h: u32,
        out: *mut ImageMetrics,
    ) -> u32;
    pub fn tidal_split_layout(
        split: *mut Split,
        area: *const Rect,
        axis: u32,
        min_first: u32,
        min_second: u32,
        initial_percent: u32,
        narrow: u32,
        out: *mut Rect,
    ) -> u32;
    pub fn tidal_split_event(split: *mut Split, event: *const u32, focused: u32) -> u32;
    pub fn tidal_place_popup(
        bounds: *const Rect,
        anchor: *const Rect,
        options: *const PopupOptions,
        out: *mut Popup,
    ) -> u32;
    pub fn tidal_focus_hit(router: *const c_void, x: u32, y: u32) -> u32;
    pub fn tidal_focus_create(capacity: u32) -> Context;
    pub fn tidal_focus_destroy(router: Context);
    pub fn tidal_focus_invalidate(router: Context);
    pub fn tidal_focus_sync(
        router: Context,
        ctx: Context,
        regions: *const FocusRegion,
        count: u32,
        modal: u32,
    ) -> u32;
    pub fn tidal_focus_sync_path(
        router: Context,
        ctx: Context,
        regions: *const FocusRegion,
        count: u32,
        modal_ids: *const u32,
        depth: u32,
    ) -> u32;
    pub fn tidal_focus_current(router: Context) -> u32;
    pub fn tidal_focus_pressed(router: Context) -> u32;
    pub fn tidal_focus_captured(router: *const c_void) -> u32;
    pub fn tidal_focus_confirmed(router: Context) -> u32;
    pub fn tidal_focus_button_caption(
        router: *const c_void,
        id: u32,
        text: *const u8,
        len: u32,
    ) -> u32;
    pub fn tidal_focus_neighbor(router: *const c_void, code: u32) -> u32;
    pub fn tidal_focus_set(router: Context, id: u32) -> u32;
    pub fn tidal_focus_bounds(router: Context, id: u32, out: *mut Rect) -> u32;
    pub fn tidal_focus_event(router: Context, event: *const u32, out: *mut FocusResult) -> u32;
    pub fn tidal_draw_rgb(
        ctx: Context,
        x: u32,
        y: u32,
        w: u32,
        h: u32,
        data: *const u8,
        len: u32,
        src_w: u32,
        src_h: u32,
        fit: u32,
        mode: u32,
        background: u32,
    ) -> u32;
    pub fn tidal_diverging_bars(
        ctx: Context,
        area: *const Rect,
        bars: *const Bar,
        count: u32,
        options: *const BarOptions,
        out: *mut Plot,
    ) -> u32;
    pub fn tidal_plot_at(plot: *const Plot, x: u32, y: u32, out: *mut BarRange) -> u32;
    pub fn tidal_plot_band(plot: *const Plot, index: u32, out: *mut Rect) -> u32;
    pub fn tidal_scale_init(
        scale: *mut Scale,
        kind: u32,
        domain_start: f64,
        domain_end: f64,
        range_start: f64,
        range_end: f64,
    ) -> u32;
    pub fn tidal_scale_project(scale: *const Scale, value: f64, out: *mut f64) -> u32;
    pub fn tidal_scale_invert(scale: *const Scale, position: f64, out: *mut f64) -> u32;
    pub fn tidal_scale_ticks(scale: *const Scale, out: *mut f64, capacity: u32) -> u32;
    pub fn tidal_scale_map(
        scale: *const Scale,
        values: *const f64,
        out: *mut f64,
        count: u32,
        inverse: u32,
    ) -> u32;
    pub fn tidal_series_nearest(x: *const Scale, xs: *const f64, count: u32, position: f64) -> u32;
    pub fn tidal_series_points(
        x: *const Scale,
        y: *const Scale,
        xs: *const f64,
        ys: *const f64,
        count: u32,
        out: *mut SeriesPoint,
        capacity: u32,
    ) -> u32;
    pub fn tidal_trace_draw(
        ctx: Context,
        area: *const Rect,
        values: *const f32,
        count: u32,
        options: *const TraceOptions,
        brush: *mut Brush,
        out: *mut TracePlot,
    ) -> u32;
    pub fn tidal_trace_hit(
        plot: *const TracePlot,
        x: u32,
        y: u32,
        dots: u32,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_trace_band(plot: *const TracePlot, first: u32, end: u32, out: *mut Rect) -> u32;
    pub fn tidal_trace_dot(
        plot: *const TracePlot,
        index: u32,
        value: f32,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_trace_value(plot: *const TracePlot, y: u32, dots: u32, out: *mut f32) -> u32;
    pub fn tidal_brush_sync(brush: *mut Brush, area: *const Rect, count: u32) -> u32;
    pub fn tidal_brush_set(brush: *mut Brush, first: u32, end: u32) -> u32;
    pub fn tidal_brush_set_directional(
        brush: *mut Brush,
        first: u32,
        end: u32,
        reverse: u32,
    ) -> u32;
    pub fn tidal_brush_cancel(brush: *mut Brush) -> u32;
    pub fn tidal_brush_event(
        brush: *mut Brush,
        words: *const [u32; 6],
        pixel: *const [u32; 4],
    ) -> u32;
    pub fn tidal_pane_project(map: *const PaneMap, x: f64, y: f64, out: *mut [f64; 2]) -> u32;
    pub fn tidal_pane_unproject(
        map: *const PaneMap,
        x: f64,
        y: f64,
        mode: u32,
        out: *mut [f64; 2],
    ) -> u32;
    pub fn tidal_pane_pointer(
        map: *const PaneMap,
        words: *const [u32; 6],
        pixel: *const [u32; 4],
        mode: u32,
        out: *mut [f64; 2],
    ) -> u32;
    pub fn tidal_gesture_init(state: *mut Gesture, repeat_ms: u32, slop_px: u32) -> u32;
    pub fn tidal_gesture_sync(state: *mut Gesture, area: *const Rect) -> u32;
    pub fn tidal_gesture_cancel(state: *mut Gesture) -> u32;
    pub fn tidal_gesture_event(
        state: *mut Gesture,
        words: *const [u32; 6],
        pixel: *const [u32; 4],
        now_ms: u64,
    ) -> u32;
    pub fn tidal_slider_init(slider: *mut Slider, maximum: u32, value: u32, page: u32) -> u32;
    pub fn tidal_slider_set(slider: *mut Slider, value: u32) -> u32;
    pub fn tidal_slider_sync(slider: *mut Slider, area: *const Rect, axis: u32) -> u32;
    pub fn tidal_slider_cancel(slider: *mut Slider) -> u32;
    pub fn tidal_slider_event(
        slider: *mut Slider,
        words: *const [u32; 6],
        pixel: *const [u32; 4],
    ) -> u32;
    pub fn tidal_slider_draw(
        slider: *mut Slider,
        ctx: Context,
        area: *const Rect,
        axis: u32,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_arrange(
        bounds: *const Rect,
        axis: u32,
        gap: u32,
        tracks: *const TrackSpec,
        count: u32,
        rects: *mut Rect,
        out: *mut Arrangement,
    ) -> u32;
    pub fn tidal_flow(
        bounds: *const Rect,
        gap: u32,
        row_gap: u32,
        alignment: u32,
        items: *const FlowItem,
        count: u32,
        rects: *mut Rect,
        out: *mut FlowResult,
    ) -> u32;
    pub fn tidal_layout_split(
        ctx: Context,
        area: *const Rect,
        axis: u32,
        gap: u32,
        tracks: *const Track,
        count: u32,
        out: *mut Rect,
    ) -> u32;
    pub fn tidal_layer_capture(ctx: Context, area: *const Rect, out: *mut Rect) -> Context;
    pub fn tidal_layer_destroy(layer: Context);
    pub fn tidal_layer_draw(
        layer: *const c_void,
        ctx: Context,
        area: *const Rect,
        source_x: u32,
        source_y: u32,
        skip_spaces: u32,
    ) -> u32;
    pub fn tidal_restyle(
        ctx: Context,
        area: *const Rect,
        fg: u32,
        bg: u32,
        opacity: u32,
        add_attrs: u32,
        remove_attrs: u32,
    ) -> u32;
    pub fn tidal_label(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        alignment: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_label_style(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        alignment: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
    ) -> u32;
    pub fn tidal_button(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_button_ex(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        state: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_checkbox(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        checked: u32,
        state: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_panel_title(
        ctx: Context,
        area: *const Rect,
        title: *const u8,
        len: u32,
        theme: *const Theme,
        inside: *mut Rect,
    ) -> u32;
    pub fn tidal_paragraph(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_markdown(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        first_row: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_picker_create(labels: *const u8, len: u32) -> Context;
    pub fn tidal_picker_create_multi(labels: *const u8, len: u32) -> Context;
    pub fn tidal_picker_checked(picker: Context, out: *mut u32, capacity: u32) -> u32;
    pub fn tidal_picker_is_checked(picker: Context, index: u32) -> u32;
    pub fn tidal_picker_set_review_enabled(picker: Context, enabled: u32) -> u32;
    pub fn tidal_picker_reviewing(picker: Context) -> u32;
    pub fn tidal_picker_set_checked(picker: Context, index: u32, checked: u32) -> u32;
    pub fn tidal_picker_destroy(picker: Context);
    pub fn tidal_picker_reset(picker: Context);
    pub fn tidal_picker_count(picker: Context) -> u32;
    pub fn tidal_picker_selected(picker: Context) -> u32;
    pub fn tidal_picker_confirmation(picker: Context) -> u32;
    pub fn tidal_picker_query(picker: Context, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_picker_event(picker: Context, words: *const u32) -> u32;
    pub fn tidal_picker_draw(
        picker: Context,
        ctx: Context,
        area: *const Rect,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_picker_draw_styled(
        picker: Context,
        ctx: Context,
        area: *const Rect,
        system: *const System,
        state: u32,
    ) -> u32;
    pub fn tidal_document_create(text: *const u8, len: u32, width: u32, wrap: u32) -> Context;
    pub fn tidal_document_destroy(doc: Context);
    pub fn tidal_document_data(doc: Context) -> *const u8;
    pub fn tidal_document_rows(doc: Context) -> u32;
    pub fn tidal_document_reflow(doc: Context, width: u32, wrap: u32) -> u32;
    pub fn tidal_document_row(doc: Context, row: u32, out: *mut DocumentRow) -> u32;
    pub fn tidal_document_locate(doc: Context, offset: u32, out: *mut DocumentPosition) -> u32;
    pub fn tidal_document_hit(doc: Context, column: u32, row: u32, out: *mut DocumentHit) -> u32;
    pub fn tidal_document_set_spans(doc: Context, spans: *const DocumentSpan, count: u32) -> u32;
    pub fn tidal_document_selection(
        doc: Context,
        anchor: u32,
        cursor: u32,
        out: *mut DocumentRange,
    ) -> u32;
    pub fn tidal_document_find(
        doc: Context,
        query: *const u8,
        len: u32,
        from: u32,
        out: *mut DocumentRange,
        capacity: u32,
    ) -> u32;
    pub fn tidal_document_draw(
        doc: Context,
        ctx: Context,
        area: *const Rect,
        first: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
        highlight: *const DocumentSpan,
    ) -> u32;
    pub fn tidal_find(
        label: *const u8,
        len: u32,
        query: *const u8,
        query_len: u32,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_excerpt(
        text: *const u8,
        len: u32,
        start: u32,
        end: u32,
        limit: u32,
        out: *mut ExcerptResult,
    ) -> u32;
    pub fn tidal_draw_excerpt(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        start: u32,
        end: u32,
        normal: *const Style,
        highlight: *const Style,
        out: *mut ExcerptResult,
    ) -> u32;
    pub fn tidal_filter_from(
        data: *const u8,
        len: u32,
        offsets: *const u32,
        count: u32,
        first: u32,
        query: *const u8,
        query_len: u32,
        indices: *mut u32,
        capacity: u32,
    ) -> u32;
    pub fn tidal_field_create(text: *const u8, length: u32, max_bytes: u32) -> Context;
    pub fn tidal_field_destroy(field: Context);
    pub fn tidal_field_set(field: Context, text: *const u8, length: u32) -> u32;
    pub fn tidal_field_insert(field: Context, text: *const u8, length: u32) -> u32;
    pub fn tidal_field_select(field: Context, anchor: u32, cursor: u32) -> u32;
    pub fn tidal_field_selected(field: *const c_void, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_field_text(field: *const c_void, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_field_can_submit(field: *const c_void) -> u32;
    pub fn tidal_field_revision(field: *const c_void) -> u64;
    pub fn tidal_field_cancel_paste(field: Context);
    pub fn tidal_field_state(field: *const c_void, out: *mut [u32; 4]) -> u32;
    pub fn tidal_field_event(field: Context, words: *const [u32; 6]) -> u32;
    pub fn tidal_field_draw(
        field: Context,
        ctx: Context,
        area: *const Rect,
        placeholder: *const u8,
        length: u32,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_field_draw_styled(
        field: Context,
        ctx: Context,
        area: *const Rect,
        placeholder: *const u8,
        length: u32,
        system: *const System,
        state: u32,
    ) -> u32;
    pub fn tidal_palette_create(records: *const u8, length: u32) -> Context;
    pub fn tidal_palette_destroy(palette: Context);
    pub fn tidal_palette_reset(palette: Context);
    pub fn tidal_palette_count(palette: Context) -> u32;
    pub fn tidal_palette_selected(palette: Context) -> u32;
    pub fn tidal_palette_query(palette: Context, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_palette_event(palette: Context, words: *const u32) -> u32;
    pub fn tidal_palette_draw(
        palette: Context,
        ctx: Context,
        area: *const Rect,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_diff_create(patch: *const u8, length: u32) -> Context;
    pub fn tidal_diff_destroy(diff: Context);
    pub fn tidal_diff_set_split(diff: Context, enabled: u32) -> u32;
    pub fn tidal_diff_select_row(diff: Context, selected: u32) -> u32;
    pub fn tidal_diff_paired_row(diff: Context) -> u32;
    pub fn tidal_diff_select_at(diff: Context, x: u32, y: u32) -> u32;
    pub fn tidal_diff_find(diff: Context, query: *const u8, length: u32, backwards: u32) -> u32;
    pub fn tidal_diff_clear_match(diff: Context);
    pub fn tidal_diff_event(diff: Context, words: *const u32) -> u32;
    pub fn tidal_diff_draw(
        diff: Context,
        ctx: Context,
        area: *const Rect,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_diff_draw_dusk(diff: Context, ctx: Context, area: *const Rect) -> u32;
    pub fn tidal_diff_get_row(diff: Context, selected: u32, out: *mut DiffRow) -> u32;
    pub fn tidal_diff_get_info(diff: Context, out: *mut DiffInfo) -> u32;
    pub fn tidal_textarea_create(text: *const u8, len: u32, max_bytes: u32) -> Context;
    pub fn tidal_textarea_destroy(editor: Context);
    pub fn tidal_textarea_set(editor: Context, text: *const u8, len: u32) -> u32;
    pub fn tidal_textarea_set_wrap(editor: Context, wrap: u32) -> u32;
    pub fn tidal_textarea_wrap(editor: *const c_void) -> u32;
    pub fn tidal_textarea_height(editor: Context, width: u32, max_rows: u32) -> u32;
    pub fn tidal_textarea_revision(editor: *const c_void) -> u64;
    pub fn tidal_textarea_modified(editor: *const c_void) -> u32;
    pub fn tidal_textarea_mark_saved(editor: Context, revision: u64) -> u32;
    pub fn tidal_textarea_find(editor: Context, query: *const u8, len: u32, flags: u32) -> u32;
    pub fn tidal_textarea_insert(editor: Context, text: *const u8, len: u32) -> u32;
    pub fn tidal_textarea_paste(editor: Context, text: *const u8, len: u32, truncated: u32) -> u32;
    pub fn tidal_textarea_select(editor: Context, anchor: u32, cursor: u32) -> u32;
    pub fn tidal_textarea_selected(editor: *const c_void, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_textarea_move_to(editor: Context, row: u32, column: u32, extend: u32) -> u32;
    pub fn tidal_textarea_submission_state(editor: *const c_void) -> u32;
    pub fn tidal_textarea_submission(editor: *const c_void, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_textarea_acknowledge_rejection(editor: *mut c_void) -> u32;
    pub fn tidal_textarea_text(editor: *const c_void, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_textarea_state(editor: *const c_void, out: *mut u32) -> u32;
    pub fn tidal_textarea_event(editor: Context, words: *const u32) -> u32;
    pub fn tidal_textarea_cancel_paste(editor: Context);
    pub fn tidal_textarea_draw(
        editor: Context,
        ctx: Context,
        area: *const Rect,
        focused: u32,
        theme: *const Theme,
    ) -> u32;
    pub fn tidal_textarea_draw_styled(
        editor: Context,
        ctx: Context,
        area: *const Rect,
        system: *const System,
        state: u32,
    ) -> u32;
    pub fn tidal_pick_with_waker(
        labels: *const u8,
        len: u32,
        mode: u32,
        flags: u32,
        rows: u32,
        cancel: *mut c_void,
    ) -> u32;
    pub fn tidal_pick_many(
        labels: *const u8,
        len: u32,
        mode: u32,
        flags: u32,
        rows: u32,
        cancel: *mut c_void,
        out: *mut u32,
        capacity: u32,
    ) -> u32;
    pub fn tidal_app_open_ex(mouse: u32, tick_ms: u32, flags: u32, rows: u32) -> *mut c_void;
    pub fn tidal_terminal_mode() -> u32;
    pub fn tidal_app_poll(
        app: *mut c_void,
        redraw: u32,
        out: *mut u32,
        waker: *mut c_void,
        timeout_ms: u32,
    ) -> u32;
    pub fn tidal_app_mouse_pixels(app: *mut c_void, out: *mut u32) -> u32;
    pub fn tidal_waker_create() -> *mut c_void;
    pub fn tidal_waker_notify(waker: *mut c_void) -> u32;
    pub fn tidal_waker_destroy(waker: *mut c_void);
    pub fn tidal_app_next_with_waker(
        app: *mut c_void,
        redraw: u32,
        out: *mut u32,
        waker: *mut c_void,
    ) -> u32;
    pub fn tidal_ease(curve: *const Bezier, progress: f64, out: *mut f64) -> u32;
    pub fn tidal_transition_init(state: *mut Transition, value: f64) -> u32;
    pub fn tidal_transition_retarget(
        state: *mut Transition,
        now: f64,
        target: f64,
        duration: f64,
        curve: *const Bezier,
    ) -> u32;
    pub fn tidal_transition_sample(
        state: *mut Transition,
        now: f64,
        reduced: u32,
        out: *mut f64,
    ) -> u32;
    pub fn tidal_app_prepare_frame(app: *mut c_void, ctx: Context, protocol: u32) -> u32;
    pub fn tidal_app_prepare_sixel_frame(
        app: *mut c_void,
        ctx: Context,
        cell_width: u32,
        cell_height: u32,
    ) -> u32;
    pub fn tidal_frame_info(ctx: *const c_void, out: *mut Frame) -> u32;
    pub fn tidal_request_frame(ctx: Context, fps: u32) -> u32;
    pub fn tidal_app_present(app: *mut c_void, ctx: Context) -> u32;
    pub fn tidal_app_request_stop(app: *mut c_void);
    pub fn tidal_app_close(app: *mut c_void) -> u32;
    pub fn tidal_version() -> u32;
    pub fn tidal_create(w: u32, h: u32) -> Context;
    pub fn tidal_destroy(ctx: Context);
    pub fn tidal_resize(ctx: Context, w: u32, h: u32) -> u32;
    pub fn tidal_set_mode(ctx: Context, mode: u32) -> u32;
    pub fn tidal_clear(ctx: Context, bg: u32);
    pub fn tidal_fill(
        ctx: Context,
        x: u32,
        y: u32,
        w: u32,
        h: u32,
        cp: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
    );
    pub fn tidal_panel(ctx: Context, x: u32, y: u32, w: u32, h: u32, fg: u32, bg: u32);
    pub fn tidal_text(
        ctx: Context,
        x: u32,
        y: u32,
        max: u32,
        text: *const u8,
        len: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
    ) -> u32;
    pub fn tidal_width(text: *const u8, len: u32) -> u32;
    pub fn tidal_grapheme_ends(text: *const u8, len: u32, ends: *mut u32, capacity: u32) -> u32;
    pub fn tidal_fitted_width(text: *const u8, len: u32, limit: u32) -> u32;
    pub fn tidal_fit_text(
        text: *const u8,
        len: u32,
        limit: u32,
        reserve_ellipsis: u32,
        out: *mut TextFit,
    ) -> u32;
    pub fn tidal_ansi_line(
        ctx: Context,
        x: u32,
        y: u32,
        max_cells: u32,
        bytes: *const u8,
        len: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
        scroll: u32,
        tab_stop: u32,
        colors: u32,
    ) -> u32;
    pub fn tidal_ansi_index_create(bytes: *const u8, len: u32, tab_stop: u32) -> Context;
    pub fn tidal_ansi_index_destroy(line: Context);
    pub fn tidal_ansi_index_width(line: *const c_void) -> u32;
    pub fn tidal_ansi_index_find_ex(
        line: *const c_void,
        query: *const u8,
        len: u32,
        options: u32,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_ansi_index_draw(
        ctx: Context,
        line: *const c_void,
        x: u32,
        y: u32,
        max_cells: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
        scroll: u32,
        colors: u32,
        ellipsis: u32,
        highlight: *const [u32; 5],
    ) -> u32;
    pub fn tidal_theme_from_colors(
        bg: u32,
        fg: u32,
        accent: u32,
        high_contrast: u32,
        out: *mut Theme,
    ) -> u32;
    pub fn tidal_contrast_ratio(a: u32, b: u32, mode: u32) -> f64;
    pub fn tidal_color_ink(bg: u32, dark: u32, light: u32, mode: u32) -> u32;
    pub fn tidal_color_scale(stops: *const u32, count: u32, out: *mut u32, size: u32) -> u32;
    pub fn tidal_oklch_from_rgb(rgb: u32, out: *mut f64) -> u32;
    pub fn tidal_oklch_to_rgb(l: f64, c: f64, h: f64) -> u32;
    pub fn tidal_oklch_in_gamut(l: f64, c: f64, h: f64) -> u32;
    pub fn tidal_oklch_max_chroma(l: f64, h: f64) -> f64;
    pub fn tidal_indexed_color(rgb: u32, out: *mut u32) -> u32;
    pub fn tidal_wrapped_height(
        text: *const u8,
        len: u32,
        width: u32,
        limit: u32,
        wrap: u32,
    ) -> u32;
    pub fn tidal_wrapped_text(
        ctx: Context,
        area: *const Rect,
        text: *const u8,
        len: u32,
        first: u32,
        wrap: u32,
        fg: u32,
        bg: u32,
        attrs: u32,
    ) -> u32;
    pub fn tidal_ansi_width(bytes: *const u8, len: u32, tab_stop: u32) -> u32;
    pub fn tidal_cell_at(ctx: Context, x: u32, y: u32, out: *mut [u32; 14]) -> u32;
    pub fn tidal_text_cursor(ctx: Context, out: *mut [u32; 2]) -> u32;
    pub fn tidal_set_text_cursor(ctx: Context, x: u32, y: u32, visible: u32) -> u32;
    pub fn tidal_line(ctx: Context, x0: u32, y0: u32, x1: u32, y1: u32, fg: u32);
    pub fn tidal_progress(ctx: Context, x: u32, y: u32, w: u32, permille: u32, fg: u32, bg: u32);
    pub fn tidal_batch(
        ctx: Context,
        records: *const u8,
        count: u32,
        strings: *const u8,
        len: u32,
    ) -> u32;
    pub fn tidal_invalidate(ctx: Context);
    pub fn tidal_render(ctx: Context) -> u32;
    pub fn tidal_render_inline(ctx: Context) -> u32;
    pub fn tidal_live_size(stream: u32, out_wh: *mut [u32; 2]) -> u32;
    pub fn tidal_render_live(
        ctx: Context,
        action: u32,
        plain: u32,
        text: *const u8,
        len: u32,
    ) -> u32;
    pub fn tidal_output(ctx: Context) -> *const u8;
    pub fn tidal_snapshot(ctx: Context, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_snapshot_svg(ctx: Context, vector_dots: u32, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_key_caption(code: u32, cp: u32, mods: u32, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_caption_valid(text: *const u8, len: u32) -> u32;
    pub fn tidal_parser_size() -> u32;
    pub fn tidal_parser_reset(storage: *mut c_void) -> u32;
    pub fn tidal_parser_begin_read(storage: *mut c_void, ctx: *const c_void) -> u32;
    pub fn tidal_parser_end_read(storage: *mut c_void, ctx: *const c_void) -> u32;
    pub fn tidal_parser_step(storage: *mut c_void, action: u32, out: *mut u32) -> u32;
}
