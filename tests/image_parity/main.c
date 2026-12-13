#include <assert.h>
#include <stdio.h>
#include <tidal.h>
#include <tidal_pixels.h>

int main(void) {
    tidal_pixels_ctx *p = tidal_pixels_create(13, 7);
    assert(p);
    assert(tidal_pixels_gradient(p, 0, 0, 13, 7, 0, 0x123456, 0x341142, 255));
    assert(tidal_pixels_push_clip(p, 2, 1, 9, 5));
    assert(tidal_pixels_rect(p, 0, 2, 8, 5, 2, 0x20cf95, 170));
    assert(tidal_pixels_line(p, 1, 6, 10, 0, 1.5f, 0xffcc66, 204));
    assert(tidal_pixels_pop_clip(p));
    assert(tidal_pixels_circle(p, 10, 4, 2, 0x759bff, 180));
    assert(tidal_pixels_pixel(p, 12, 0, 0xff0099, 255));
    const uint8_t *rgb = tidal_pixels_data(p);
    const uint32_t len = 13 * 7 * 3;
    fwrite(rgb, 1, len, stdout);

    const uint32_t modes[] = {TIDAL_IMAGE_QUADRANTS, TIDAL_IMAGE_HALF, TIDAL_IMAGE_MONO, TIDAL_IMAGE_QUADRANTS};
    for (uint32_t fit = TIDAL_IMAGE_CONTAIN; fit <= TIDAL_IMAGE_COVER; fit++) {
        for (int i = 0; i < 4; i++) {
            tidal_ctx *ui = tidal_create(10, 5);
            assert(ui);
            if (i == 3) assert(tidal_set_mode(ui, 2));
            assert(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            uint8_t text[256];
            uint32_t n = tidal_snapshot(ui, text, sizeof text);
            assert(n && n <= sizeof text);
            fwrite(text, 1, n, stdout);
            putchar(0);
            n = tidal_render(ui);
            assert(n && n != TIDAL_RENDER_ERROR);
            fwrite(tidal_output(ui), 1, n, stdout);
            putchar(0);
            assert(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            assert(tidal_render(ui) == 0);
            tidal_destroy(ui);
        }
    }
    tidal_pixels_destroy(p);
    return fflush(stdout) == 0 ? 0 : 1;
}
