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

/* data must reference exactly len = 3*src_w*src_h RGB24 bytes. */
uint32_t tidal_pixels_composite(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t len,
                                uint32_t src_w, uint32_t src_h, float x, float y, float w,
                                float h, float radius, uint32_t alpha);

/* An 8-bit coverage mask. Exactly len = w*h bytes, row order.
 * Useful for host-shaped text and icon masks. */
uint32_t tidal_pixels_mask(tidal_pixels_ctx *ctx, const uint8_t *data, uint32_t len,
                           uint32_t w, uint32_t h, int32_t x, int32_t y,
                           uint32_t rgb, uint32_t alpha);

/* UTF-8 text up to 4096 bytes. Advance in pixels, -1 on rejection.
 * size 1..256 px, bold 0 or 1, tracking -64..64 px. Position is top-left. */
float tidal_pixels_measure(const char *value, uint32_t len, float size, uint32_t bold,
                           float tracking);
float tidal_pixels_text(tidal_pixels_ctx *ctx, float x, float y, const char *value,
                        uint32_t len, float size, uint32_t bold, float tracking,
                        uint32_t rgb, uint32_t alpha);

/* Encode a full Kitty image at cursor position, or delete the given image.
 * Returns a byte count (0 on error). Use nonzero IDs unique to the owner.
 * cols/rows are a cell placement and have the same limits as pixel dimensions.
 * Read exactly that many bytes from output, valid until the next encoding,
 * resize or destroy. Only send these bytes to known compatible terminals. */
uint32_t tidal_pixels_kitty(tidal_pixels_ctx *ctx, uint32_t id, uint32_t cols, uint32_t rows);
uint32_t tidal_pixels_remove_kitty(tidal_pixels_ctx *ctx, uint32_t id);
const uint8_t *tidal_pixels_output(tidal_pixels_ctx *ctx);

#ifdef __cplusplus
}
#endif
#endif
