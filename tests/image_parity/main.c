#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <tidal.h>
#include <tidal_pixels.h>

/* Calls must still execute when optimized builds define NDEBUG. */
#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Failed at line %d: %s\n", __LINE__, #expr); \
    return 1; \
} } while (0)

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    tidal_pixels_ctx *p = tidal_pixels_create(13, 7);
    CHECK(p);
    CHECK(tidal_pixels_gradient(p, 0, 0, 13, 7, 0, 0x123456, 0x341142, 255));
    CHECK(tidal_pixels_push_clip(p, 2, 1, 9, 5));
    CHECK(tidal_pixels_rect(p, 0, 2, 8, 5, 2, 0x20cf95, 170));
    CHECK(tidal_pixels_line(p, 1, 6, 10, 0, 1.5f, 0xffcc66, 204));
    CHECK(tidal_pixels_pop_clip(p));
    CHECK(tidal_pixels_circle(p, 10, 4, 2, 0x759bff, 180));
    CHECK(tidal_pixels_pixel(p, 12, 0, 0xff0099, 255));
    const uint8_t *rgb = tidal_pixels_data(p);
    const uint32_t len = 13 * 7 * 3;
    CHECK(rgb && fwrite(rgb, 1, len, stdout) == len);

    const uint32_t modes[] = {TIDAL_IMAGE_QUADRANTS, TIDAL_IMAGE_HALF, TIDAL_IMAGE_MONO, TIDAL_IMAGE_QUADRANTS};
    for (uint32_t fit = TIDAL_IMAGE_CONTAIN; fit <= TIDAL_IMAGE_COVER; fit++) {
        for (int i = 0; i < 4; i++) {
            tidal_ctx *ui = tidal_create(10, 5);
            CHECK(ui);
            if (i == 3) CHECK(tidal_set_mode(ui, 2));
            CHECK(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            uint8_t text[256];
            uint32_t n = tidal_snapshot(ui, text, sizeof text);
            CHECK(n && n <= sizeof text);
            CHECK(fwrite(text, 1, n, stdout) == n && putchar(0) != EOF);
            n = tidal_render(ui);
            CHECK(n && n != TIDAL_RENDER_ERROR);
            CHECK(fwrite(tidal_output(ui), 1, n, stdout) == n && putchar(0) != EOF);
            CHECK(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            CHECK(tidal_render(ui) == 0);
            tidal_destroy(ui);
        }
    }
    tidal_pixels_destroy(p);
    return fflush(stdout) == 0 ? 0 : 1;
}
