//! Private native declarations for include/tidal_pixels.h (ABI 1).
//! Rust passes slices directly and uses the detailed PNG status entry point.
use crate::{
    ffi, Gradient, ImageViewport, PathBounds, PathCommand, PixelTrace, Rect, TextMetrics, Theme,
    Transform,
};
use std::ffi::c_void;

type Context = *mut c_void;

#[repr(C)]
#[derive(Default)]
pub struct PathNearest {
    pub x: f32,
    pub y: f32,
    pub distance: f64,
    pub t: f64,
    pub segment: u32,
    reserved: u32,
}

extern "C" {
    pub fn tidal_pixels_hint_bar(
        ctx: Context,
        area: *const Rect,
        cell_w: u32,
        cell_h: u32,
        items: *const ffi::Hint,
        count: u32,
        options: *const ffi::HintBarOptions,
        theme: *const Theme,
        slots: *mut ffi::HintPlacement,
        out: *mut ffi::HintBarLayout,
        clip: *mut Rect,
    ) -> u32;
    pub fn tidal_pixels_version() -> u32;
    pub fn tidal_pixels_color_at(ctx: *const c_void, x: u32, y: u32) -> u32;
    pub fn tidal_pixels_view_init(
        view: *mut ImageViewport,
        source_w: u32,
        source_h: u32,
        width: u32,
        height: u32,
    ) -> u32;
    pub fn tidal_pixels_view_resize(view: *mut ImageViewport, width: u32, height: u32) -> u32;
    pub fn tidal_pixels_view_reset(view: *mut ImageViewport) -> u32;
    pub fn tidal_pixels_view_move_to(view: *mut ImageViewport, x: f64, y: f64) -> u32;
    pub fn tidal_pixels_view_drag(view: *mut ImageViewport, dx: f64, dy: f64) -> u32;
    pub fn tidal_pixels_view_zoom_at(view: *mut ImageViewport, zoom: f64, x: f64, y: f64) -> u32;
    pub fn tidal_pixels_view_scale(view: *const ImageViewport) -> f64;
    pub fn tidal_pixels_view_project(
        view: *const ImageViewport,
        x: f64,
        y: f64,
        out: *mut [f64; 2],
    ) -> u32;
    pub fn tidal_pixels_view_unproject(
        view: *const ImageViewport,
        x: f64,
        y: f64,
        out: *mut [f64; 2],
    ) -> u32;
    pub fn tidal_pixels_view_pixel_at(
        view: *const ImageViewport,
        x: f64,
        y: f64,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_pixels_draw_view(
        ctx: Context,
        source: *const c_void,
        view: *const ImageViewport,
        x: i32,
        y: i32,
        sampling: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_transform_inverse(transform: *const Transform, out: *mut Transform) -> u32;
    pub fn tidal_pixels_transform_point(
        transform: *const Transform,
        x: f32,
        y: f32,
        out: *mut [f32; 2],
    ) -> u32;
    pub fn tidal_pixels_transform_vector(
        transform: *const Transform,
        dx: f32,
        dy: f32,
        out: *mut [f32; 2],
    ) -> u32;
    pub fn tidal_pixels_path_create(
        commands: *const PathCommand,
        count: u32,
        tolerance: f32,
    ) -> Context;
    pub fn tidal_pixels_path_destroy(path: Context);
    pub fn tidal_pixels_path_bounds(
        path: *const c_void,
        transform: *const Transform,
        stroke_width: f32,
        out: *mut PathBounds,
    ) -> i32;
    pub fn tidal_pixels_path_nearest(
        path: *const c_void,
        transform: *const Transform,
        x: f32,
        y: f32,
        out: *mut PathNearest,
    ) -> i32;
    pub fn tidal_pixels_path_contains(
        path: *const c_void,
        transform: *const Transform,
        rule: u32,
        x: f32,
        y: f32,
    ) -> i32;
    pub fn tidal_pixels_path_contains_stroke(
        path: *const c_void,
        transform: *const Transform,
        width: f32,
        x: f32,
        y: f32,
    ) -> i32;
    pub fn tidal_pixels_fill_path(
        ctx: Context,
        path: *const c_void,
        transform: *const Transform,
        rule: u32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_stroke_path(
        ctx: Context,
        path: *const c_void,
        transform: *const Transform,
        width: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_create(w: u32, h: u32) -> Context;
    pub fn tidal_pixels_resize(ctx: Context, w: u32, h: u32) -> u32;
    pub fn tidal_pixels_load_png_status(
        ctx: Context,
        data: *const u8,
        n: u32,
        max_width: u32,
        max_height: u32,
        background: u32,
        flags: u32,
    ) -> u32;
    pub fn tidal_pixels_destroy(ctx: Context);
    pub fn tidal_pixels_width(ctx: Context) -> u32;
    pub fn tidal_pixels_height(ctx: Context) -> u32;
    pub fn tidal_pixels_data(ctx: Context) -> *mut u8;
    pub fn tidal_pixels_push_clip(ctx: Context, x: f32, y: f32, w: f32, h: f32) -> u32;
    pub fn tidal_pixels_pop_clip(ctx: Context) -> u32;
    pub fn tidal_pixels_clear(ctx: Context, rgb: u32) -> u32;
    pub fn tidal_pixels_pixel(ctx: Context, x: i32, y: i32, rgb: u32, alpha: u32) -> u32;
    pub fn tidal_pixels_rect(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_border(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        thickness: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_gradient(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        top: u32,
        bottom: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_sample_gradient(
        paint: *const Gradient,
        x: f32,
        y: f32,
        out: *mut [u32; 2],
    ) -> u32;
    pub fn tidal_pixels_paint_rect(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        paint: *const Gradient,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_fill_gradient(
        ctx: Context,
        path: *const c_void,
        transform: *const Transform,
        rule: u32,
        paint: *const Gradient,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_stroke_gradient(
        ctx: Context,
        path: *const c_void,
        transform: *const Transform,
        width: f32,
        paint: *const Gradient,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_shadow(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        blur: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_glass(
        ctx: Context,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        blur: u32,
        tint: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_circle(
        ctx: Context,
        cx: f32,
        cy: f32,
        radius: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_glow(
        ctx: Context,
        cx: f32,
        cy: f32,
        radius: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_line(
        ctx: Context,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        thickness: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_trace(
        ctx: Context,
        plot: *const PixelTrace,
        values: *const f32,
        thickness: f32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_trace_point(
        plot: *const PixelTrace,
        index: u32,
        value: f32,
        out: *mut [f32; 2],
    ) -> u32;
    pub fn tidal_pixels_composite(
        ctx: Context,
        data: *const u8,
        len: u32,
        src_w: u32,
        src_h: u32,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        radius: f32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_mask(
        ctx: Context,
        data: *const u8,
        len: u32,
        w: u32,
        h: u32,
        x: i32,
        y: i32,
        rgb: u32,
        alpha: u32,
    ) -> u32;
    pub fn tidal_pixels_measure(
        value: *const u8,
        len: u32,
        size: f32,
        bold: u32,
        tracking: f32,
    ) -> f32;
    pub fn tidal_pixels_set_atlas(ctx: Context, data: *const u8, len: u32) -> u32;
    pub fn tidal_pixels_metrics(
        ctx: *const c_void,
        value: *const u8,
        len: u32,
        size: f32,
        bold: u32,
        tracking: f32,
        out: *mut TextMetrics,
    ) -> u32;
    pub fn tidal_pixels_text(
        ctx: Context,
        x: f32,
        y: f32,
        value: *const u8,
        len: u32,
        size: f32,
        bold: u32,
        tracking: f32,
        rgb: u32,
        alpha: u32,
    ) -> f32;
    pub fn tidal_pixels_encode_png(ctx: Context) -> u32;
    pub fn tidal_pixels_kitty(ctx: Context, id: u32, cols: u32, rows: u32) -> u32;
    pub fn tidal_pixels_remove_kitty(ctx: Context, id: u32) -> u32;
    pub fn tidal_pixels_output(ctx: Context) -> *const u8;
}
