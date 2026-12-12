//! Private declarations for the subset of include/tidal.h used by this crate.
//! Use the matching library from this release (ABI 1 including snapshot).
use std::ffi::c_void;

pub type Context = *mut c_void;

extern "C" {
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
    pub fn tidal_output(ctx: Context) -> *const u8;
    pub fn tidal_snapshot(ctx: Context, out: *mut u8, capacity: u32) -> u32;
    pub fn tidal_parser_size() -> u32;
    pub fn tidal_parser_reset(storage: *mut c_void) -> u32;
    pub fn tidal_parser_step(storage: *mut c_void, action: u32, out: *mut u32) -> u32;
}
