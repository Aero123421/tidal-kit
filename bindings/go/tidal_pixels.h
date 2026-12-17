#ifndef TIDAL_PIXELS_H
#define TIDAL_PIXELS_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Optional Tidal Pixels ABI 1. Link with tidal_pixels. No implicit I/O.
 * A handle has one exclusive owner. Do not share it across concurrent calls.
 * Provide live handles, valid lengths and readable, non-overlapping inputs.
 * Do not free any returned buffers or hold Wasm views across allocations. */
#define TIDAL_PIXELS_ABI_VERSION 1u
typedef struct tidal_pixels_ctx tidal_pixels_ctx;
uint32_t tidal_pixels_version(void);

/* A surface starts black. Axes 1..8192, total at most 8,388,608 pixels.
 * Creation returns NULL on failure. Resize returns 1 on success and 0 on
 * error, preserves the old state on error, clears on size changes and is
 * disallowed inside a clip. Destroy once. */
tidal_pixels_ctx *tidal_pixels_create(uint32_t w, uint32_t h);
uint32_t tidal_pixels_resize(tidal_pixels_ctx *ctx, uint32_t w, uint32_t h);
/* Optional since 1.0.1. Bounded 8-bit non-interlaced PNG in memory, max
 * 16 MiB. Preserves aspect ratio within max_width x max_height, never
 * enlarges. Flattens alpha on background (0xRRGGBB). Accepts staged input.
 * Success (1) replaces pixels and can change the size. Reacquire all views.
 * Failure (0) preserves the old image. Clips must be balanced first. */
uint32_t tidal_pixels_load_png(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t n,
                               uint32_t max_width, uint32_t max_height, uint32_t background);
/* Optional since 1.2.0. Same replacement and view lifetime rules as above.
 * Returns TIDAL_PNG_OK (zero) on success, a nonzero status on failure.
 * Source up to 8192 x 8192, or 8192 x 32768 with TIDAL_PNG_ALLOW_TALL.
 * Both modes cap the source at 16 MiB and 16,777,216 pixels. Output bounds
 * follow the surface limits. Pass 0 for default flags. */
#define TIDAL_PNG_ALLOW_TALL 1u
/* Use TIDAL_PNG_EXACT alone with zero size arguments for original dimensions
 * (2.0+). Fail without resizing if either axis exceeds 8,192 or there are
 * more than 8,388,608 pixels. Alpha is still composited over background. */
#define TIDAL_PNG_EXACT 2u
#define TIDAL_PNG_OK 0u
#define TIDAL_PNG_INVALID_OPTIONS 1u
#define TIDAL_PNG_INVALID 2u
#define TIDAL_PNG_UNSUPPORTED 3u
#define TIDAL_PNG_TOO_LARGE 4u
#define TIDAL_PNG_ANIMATED 5u
#define TIDAL_PNG_NO_MEMORY 6u
uint32_t tidal_pixels_load_png_status(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t n,
                                      uint32_t max_width, uint32_t max_height,
                                      uint32_t background, uint32_t flags);
void tidal_pixels_destroy(tidal_pixels_ctx *ctx);
uint32_t tidal_pixels_width(tidal_pixels_ctx *ctx);
uint32_t tidal_pixels_height(tidal_pixels_ctx *ctx);

/* Mutable tightly packed RGB24 in row order. Handle-owned 3*w*h bytes,
 * valid until resize or destroy. Writes bypass the drawable clip. */
uint8_t *tidal_pixels_data(tidal_pixels_ctx *ctx);
/* Sample one absolute pixel in the surface, independent of the draw clip.
 * Returns 0xRRGGBB or UINT32_MAX for bad coordinates or a null handle. */
uint32_t tidal_pixels_color_at(const tidal_pixels_ctx *ctx, uint32_t x, uint32_t y);

/* Optional shortcut bars. Include tidal.h for the shared record definitions.
 * These forward declarations keep the pixels header usable on its own. */
struct tidal_rect;
struct tidal_hint;
struct tidal_hint_bar_options;
struct tidal_theme;
struct tidal_hint_placement;
struct tidal_hint_bar_layout;
/* Paint the same layout as tidal_hint_bar at area->w / cell_w columns
 * and area->h / cell_h rows. area is an absolute pixel rectangle with
 * endpoints <= 8192. Both cell dimensions must be 1..8192. Start with
 * 10 by 24. Uses the current clip and optional glyph atlas. slots and
 * out are in LOCAL CELLS. clip is in absolute PIXELS. For a hit inside
 * clip, subtract the area origin and divide by the cell dimensions.
 * Any output can be NULL. Returns visible count, TIDAL_PIXELS_USE_CELLS
 * for missing glyphs or type too small to render, or UINT32_MAX for
 * invalid input. Both exceptional results leave pixels and outputs intact.
 * All pointer and text limits from tidal_hint_bar apply. */
#define TIDAL_PIXELS_USE_CELLS (UINT32_MAX - 1u)
uint32_t tidal_pixels_hint_bar(tidal_pixels_ctx *ctx, const struct tidal_rect *area,
                               uint32_t cell_w, uint32_t cell_h,
                               const struct tidal_hint *items, uint32_t count,
                               const struct tidal_hint_bar_options *options,
                               const struct tidal_theme *theme,
                               struct tidal_hint_placement *slots,
                               struct tidal_hint_bar_layout *out, struct tidal_rect *clip);

/* Optional input staging area, mainly for Wasm. Max 25,165,824 bytes.
 * The next input request, resize or destroy can invalidate the pointer. */
uint8_t *tidal_pixels_input(tidal_pixels_ctx *ctx, uint32_t n);

/* Unless specified otherwise, uint32_t functions below return 1 on success,
 * 0 on rejection. All coordinates are absolute even inside a clip. Offscreen
 * drawing is valid. Floats must be finite, magnitude <= 1,048,576. Dimensions,
 * radii and thickness are nonnegative. RGB is 0xRRGGBB, alpha is 0..255.
 * Clips are intersected and nested, with at most 32 active at once. */
uint32_t tidal_pixels_push_clip(tidal_pixels_ctx *ctx, float x, float y, float w, float h);
uint32_t tidal_pixels_pop_clip(tidal_pixels_ctx *ctx);
uint32_t tidal_pixels_clear(tidal_pixels_ctx *ctx, uint32_t rgb);
uint32_t tidal_pixels_pixel(tidal_pixels_ctx *ctx, int32_t x, int32_t y, uint32_t rgb,
                            uint32_t alpha);
uint32_t tidal_pixels_rect(tidal_pixels_ctx *ctx, float x, float y, float w, float h,
                           float radius, uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_border(tidal_pixels_ctx *ctx, float x, float y, float w, float h,
                             float radius, float thickness, uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_gradient(tidal_pixels_ctx *ctx, float x, float y, float w, float h,
                               float radius, uint32_t top, uint32_t bottom, uint32_t alpha);

/* Blur radii 0..256. Glass lazily reserves up to 3*w*h scratch bytes. */
uint32_t tidal_pixels_shadow(tidal_pixels_ctx *ctx, float x, float y, float w, float h,
                             float radius, float blur, uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_glass(tidal_pixels_ctx *ctx, float x, float y, float w, float h,
                            float radius, uint32_t blur, uint32_t tint, uint32_t alpha);
uint32_t tidal_pixels_circle(tidal_pixels_ctx *ctx, float cx, float cy, float radius,
                             uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_glow(tidal_pixels_ctx *ctx, float cx, float cy, float radius,
                           uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_line(tidal_pixels_ctx *ctx, float x0, float y0, float x1, float y1,
                           float thickness, uint32_t rgb, uint32_t alpha);

/* Stroke a regularly sampled signal over the existing pixels. Integer pixel
 * coordinates. Nonempty area within [0,8192) on each axis. Use columns=0
 * for a standalone chart, or the terminal plot width (1..8192) to align
 * with tidal_trace_hit. Count 0..1048576. Finite min <= max, with equal
 * bounds centered. Nonfinite samples lift the pen. Segments blend separately.
 * Thickness in (0,16]. Samples are count aligned native floats, borrowed
 * for this call and nullable only at zero count. Errors leave pixels intact. */
typedef struct tidal_pixels_plot {
    uint32_t x, y, w, h, columns, count;
    float min, max;
} tidal_pixels_plot;
uint32_t tidal_pixels_trace(tidal_pixels_ctx *ctx, const tidal_pixels_plot *plot,
                            const float *values, float thickness, uint32_t rgb, uint32_t alpha);
/* Map a sample index and value to an absolute pixel center before the canvas
 * clip. Returns 1 and writes (x,y), or 0 for a miss or invalid input without
 * changing the destination. No surface handle required. */
uint32_t tidal_pixels_trace_point(const tidal_pixels_plot *plot, uint32_t index,
                                  float value, float out[2]);

/* Optional since 2.0.0. Compile one or more contours and reuse them across
 * surfaces. A path owns its points independently of both inputs and surfaces.
 * Commands begin with MOVE or ARC. CLOSE joins the current contour to its
 * first point. Begin the next contour with MOVE or ARC.
 * MOVE, LINE use x1,y1. QUADRATIC uses the first pair as the control and
 * ends at x2,y2. CUBIC uses two controls and ends at x3,y3. CLOSE takes no
 * points. Unused coordinates are ignored.
 * ARC uses (x1,y1) as center, (x2,y2) as positive radii, x3 as the
 * start angle and y3 as a signed sweep up to one turn, in radians.
 * Zero points right, positive angles turn clockwise. An arc starts a
 * contour if necessary or draws a line to the start point. Zero sweep
 * stops there. The last point of a full turn exactly repeats its start. */
typedef struct tidal_pixels_path tidal_pixels_path;
enum tidal_path_kind {
    TIDAL_PATH_MOVE = 0, TIDAL_PATH_LINE = 1, TIDAL_PATH_QUADRATIC = 2,
    TIDAL_PATH_CUBIC = 3, TIDAL_PATH_CLOSE = 4, TIDAL_PATH_ARC = 5
};
enum tidal_fill_rule { TIDAL_EVEN_ODD = 0, TIDAL_NON_ZERO = 1 };
typedef struct tidal_path_command {
    uint32_t kind;
    float x1, y1, x2, y2, x3, y3;
} tidal_path_command;
typedef struct tidal_transform {
    float a, b, c, d, tx, ty;
} tidal_transform;
typedef struct tidal_path_bounds {
    double min_x, min_y, max_x, max_y;
} tidal_path_bounds;
typedef struct tidal_path_nearest {
    float x, y;
    double distance, t;
    uint32_t segment, reserved;
} tidal_path_nearest;

/* NULL denotes the identity transform. Points include translation and
 * displacement vectors omit it. Components, inputs and results must be in
 * [-1048576,1048576]. Inversion permits in-place use and rejects singular
 * matrices, including those that lose rank after rounding. Returns 1 on
 * success or 0 without writing out on invalid or out-of-range input. */
uint32_t tidal_pixels_transform_inverse(const tidal_transform *transform, tidal_transform *out);
uint32_t tidal_pixels_transform_point(const tidal_transform *transform,
                                      float x, float y, float out[2]);
uint32_t tidal_pixels_transform_vector(const tidal_transform *transform,
                                       float dx, float dy, float out[2]);

/* Supply 1..1024 commands. Curves flatten to at most 1024 vertices in all,
 * using tolerance in path units (0.001..4096, try 0.2 at 1:1). A smaller
 * tolerance preserves detail when enlarged. NULL on invalid input,
 * excessive complexity or allocation failure. Destroy a successful path once. */
tidal_pixels_path *tidal_pixels_path_create(const tidal_path_command *commands,
                                            uint32_t count, float tolerance);
void tidal_pixels_path_destroy(tidal_pixels_path *path);
/* Pass NULL for the identity transform. Otherwise a point maps to
 * (a*x + c*y + tx, b*x + d*y + ty). Coefficients and transformed points
 * follow the coordinate limits above. Fill closes open contours. Strokes
 * have round caps and joins. Width is in device pixels, > 0 and <= 16384. */
uint32_t tidal_pixels_fill_path(tidal_pixels_ctx *ctx, const tidal_pixels_path *path,
                                const tidal_transform *transform, uint32_t rule,
                                uint32_t rgb, uint32_t alpha);
uint32_t tidal_pixels_stroke_path(tidal_pixels_ctx *ctx, const tidal_pixels_path *path,
                                  const tidal_transform *transform, float width,
                                  uint32_t rgb, uint32_t alpha);
/* Gradients have two distinct points in absolute device coordinates.
 * LINEAR projects onto the vector from the first to the second point.
 * RADIAL uses the distance from the first point divided by its length.
 * SWEEP measures a clockwise fraction of a turn from that ray. The
 * center has value zero. Neither clipping nor a path transform moves
 * the paint. PAD clamps to [0,1], REPEAT wraps at one and REFLECT
 * alternates direction. SWEEP already covers one turn.
 *
 * Supply 2..16 stops with nondecreasing offsets in [0,1]. The last
 * stop at an exact offset wins. Colors hold beyond the outer stops.
 * Interpolation uses premultiplied OKLab and rounds to 8-bit sRGB
 * and alpha. Only the first count entries are read. */
enum tidal_gradient_kind { TIDAL_GRADIENT_LINEAR = 0, TIDAL_GRADIENT_RADIAL = 1, TIDAL_GRADIENT_SWEEP = 2 };
enum tidal_gradient_spread { TIDAL_GRADIENT_PAD = 0, TIDAL_GRADIENT_REPEAT = 1, TIDAL_GRADIENT_REFLECT = 2 };
#define TIDAL_GRADIENT_MAX_STOPS 16u
typedef struct tidal_gradient_stop { float offset; uint32_t rgb, alpha; } tidal_gradient_stop;
typedef struct tidal_gradient {
    uint32_t kind, spread, count;
    float x0, y0, x1, y1;
    tidal_gradient_stop stops[TIDAL_GRADIENT_MAX_STOPS];
} tidal_gradient;
/* Sample the exact point, writing RGB then alpha. Drawing samples pixel
 * centers (x + 0.5, y + 0.5) and multiplies by the overall alpha and
 * shape coverage. Invalid inputs leave all output unchanged. */
uint32_t tidal_pixels_sample_gradient(const tidal_gradient *paint, float x, float y, uint32_t out[2]);
uint32_t tidal_pixels_paint_rect(tidal_pixels_ctx *ctx, float x, float y, float w, float h, float radius,
                                 const tidal_gradient *paint, uint32_t alpha);
uint32_t tidal_pixels_fill_gradient(tidal_pixels_ctx *ctx, const tidal_pixels_path *path,
                                    const tidal_transform *transform, uint32_t rule,
                                    const tidal_gradient *paint, uint32_t alpha);
uint32_t tidal_pixels_stroke_gradient(tidal_pixels_ctx *ctx, const tidal_pixels_path *path,
                                      const tidal_transform *transform, float width,
                                      const tidal_gradient *paint, uint32_t alpha);

/* Query a device-space point using the same geometry. Ignores surface clips
 * and opacity. Returns 1 inside, 0 outside and -1 on invalid input. */
int32_t tidal_pixels_path_contains(const tidal_pixels_path *path,
                                   const tidal_transform *transform, uint32_t rule,
                                   float x, float y);
int32_t tidal_pixels_path_contains_stroke(const tidal_pixels_path *path,
                                          const tidal_transform *transform, float width,
                                          float x, float y);

/* Device-space geometry of the flattened segments, including explicit
 * closing edges. Ignores clips, opacity and isolated moves. Returns 1 and
 * writes out, 0 for no segments or -1 on invalid input. Leaves out unchanged
 * unless successful. Width 0 gives inclusive centerline bounds. A positive
 * width up to 16384 expands by half the width for round caps and joins. */
int32_t tidal_pixels_path_bounds(const tidal_pixels_path *path,
                                 const tidal_transform *transform, float stroke_width,
                                 tidal_path_bounds *out);
/* Snap to the nearest point on the centerline. Distance is in device pixels.
 * The first zero-based segment wins ties, including across contours.
 * t is its fraction in [0,1], zero for a collapsed edge. reserved is zero. */
int32_t tidal_pixels_path_nearest(const tidal_pixels_path *path,
                                  const tidal_transform *transform, float x, float y,
                                  tidal_path_nearest *out);

/* A fitted and pannable image plane. No allocation or retained pointers.
 * Initialize with view_init. The fields may be read and the whole record
 * copied. Use the functions to change it. Source axes 1..8192, target
 * axes 1..65535. Center is in source coordinates. Zoom relative to fit is
 * clamped to 1..8192. Display coordinates are local to the target. A pixel
 * center is (x+0.5, y+0.5). Geometry arguments must be finite with absolute
 * value <= 1,048,576. On failure, leave the view and outputs untouched. */
typedef struct tidal_image_view {
    uint32_t source_w, source_h, width, height;
    double center_x, center_y, zoom;
} tidal_image_view;
uint32_t tidal_pixels_view_init(tidal_image_view *view, uint32_t source_w, uint32_t source_h,
                                uint32_t width, uint32_t height);
uint32_t tidal_pixels_view_resize(tidal_image_view *view, uint32_t width, uint32_t height);
uint32_t tidal_pixels_view_reset(tidal_image_view *view);
uint32_t tidal_pixels_view_move_to(tidal_image_view *view, double source_x, double source_y);
uint32_t tidal_pixels_view_drag(tidal_image_view *view, double dx, double dy);
uint32_t tidal_pixels_view_zoom_at(tidal_image_view *view, double zoom, double x, double y);
/* Display pixels per source pixel. Zero means invalid view. */
double tidal_pixels_view_scale(const tidal_image_view *view);
/* Projection is continuous and unclipped, including outside the image. */
uint32_t tidal_pixels_view_project(const tidal_image_view *view, double x, double y, double out[2]);
uint32_t tidal_pixels_view_unproject(const tidal_image_view *view, double x, double y, double out[2]);
/* 1 for a hit, 0 for margins or outside, UINT32_MAX for bad arguments.
 * Only a hit writes the two zero-based source pixel indices. */
uint32_t tidal_pixels_view_pixel_at(const tidal_image_view *view, double x, double y, uint32_t out[2]);

/* Auto averages the covered source area when shrinking and preserves exact
 * pixels when magnifying. Linear uses bilinear sampling at every scale.
 * Draw from a distinct source surface with matching dimensions into a
 * target at (x,y) in the destination. Respect its clip. The target's
 * margins and all pixels outside it remain untouched. */
enum tidal_sampling { TIDAL_SAMPLE_AUTO = 0, TIDAL_SAMPLE_NEAREST = 1, TIDAL_SAMPLE_LINEAR = 2 };
uint32_t tidal_pixels_draw_view(tidal_pixels_ctx *ctx, const tidal_pixels_ctx *source,
                                const tidal_image_view *view, int32_t x, int32_t y,
                                uint32_t sampling, uint32_t alpha);

/* data must reference exactly len = 3*src_w*src_h RGB24 bytes. */
uint32_t tidal_pixels_composite(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t len,
                                uint32_t src_w, uint32_t src_h, float x, float y, float w,
                                float h, float radius, uint32_t alpha);

/* An 8-bit coverage mask. Exactly len = w*h bytes, row order.
 * Useful for host-shaped text and icon masks. */
uint32_t tidal_pixels_mask(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t len,
                           uint32_t w, uint32_t h, int32_t x, int32_t y,
                           uint32_t rgb, uint32_t alpha);

/* Optional fallback for labels outside the built-in face. Install a copy of
 * a TKA1 file (up to 16 MiB). Clear with NULL,0. Returns 1 on success.
 * On failure (0) the previous atlas remains installed. The copy belongs to
 * this surface through resizes and PNG loads until cleared or replaced.
 * Both weights use masks at exact matching pixel sizes. */
uint32_t tidal_pixels_set_atlas(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t len);

/* Bounds relative to a pen at the top of the em at (0,0), ignoring clip
 * and opacity. They enclose the outline control points and mask rectangles.
 * All four edges are zero for empty ink. Space contributes to advance.
 * Baseline is the y offset. fallback counts matched masks, missing counts
 * replacement glyphs. Use NULL ctx to measure the built-in face alone.
 * Returns 1 on success or 0 without writing out on failure. */
typedef struct tidal_text_metrics {
    float advance, baseline, left, top, right, bottom;
    uint32_t fallback, missing;
} tidal_text_metrics;
uint32_t tidal_pixels_metrics(const tidal_pixels_ctx *ctx, const char *value, uint32_t len,
                              float size, uint32_t bold, float tracking, tidal_text_metrics *out);

/* UTF-8 text up to 4096 bytes. Nonnegative advance in pixels, -1 on rejection.
 * size 1..256 px, bold 0 or 1, tracking -64..64 px. Position is top-left.
 * measure uses only the built-in face. For text on a surface with an atlas
 * pass that surface to tidal_pixels_metrics and use its advance. */
float tidal_pixels_measure(const char *value, uint32_t len, float size, uint32_t bold,
                           float tracking);
float tidal_pixels_text(tidal_pixels_ctx *ctx, float x, float y, const char *value,
                        uint32_t len, float size, uint32_t bold, float tracking,
                        uint32_t rgb, uint32_t alpha);

/* Encode the entire surface, independent of clip, as a non-interlaced
 * RGB8 PNG. Returns its byte count or 0 on failure. The PNG can exceed
 * the 16 MiB decoder limit. Read that many bytes from tidal_pixels_output
 * before another encoding, successful image replacement, resize or destroy. */
uint32_t tidal_pixels_encode_png(tidal_pixels_ctx *ctx);

/* Encode a full Kitty image at cursor position, or delete the given image.
 * Returns a byte count (0 on error). Use nonzero IDs unique to the owner.
 * cols/rows are a cell placement and have the same limits as pixel dimensions.
 * Read exactly that many bytes from output, valid until the next encoding,
 * image replacement, resize or destroy. Only send these bytes to known
 * compatible terminals. */
uint32_t tidal_pixels_kitty(tidal_pixels_ctx *ctx, uint32_t id, uint32_t cols, uint32_t rows);
uint32_t tidal_pixels_remove_kitty(tidal_pixels_ctx *ctx, uint32_t id);
const uint8_t *tidal_pixels_output(tidal_pixels_ctx *ctx);

#ifdef __cplusplus
}
#endif
#endif
