#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Trace parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

static void record(const uint8_t *bytes, uint32_t n) {
    CHECK(bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    tidal_ctx *ui = tidal_create(12, 6);
    const tidal_rect top = {1, 1, 9, 2}, lane = {4, 4, 11, 4};
    const float small[] = {0, 7, NAN, -1, 1};
    const tidal_trace_options opts = {0x69e1e5, 0x0b0e18, 0, 0x69e1e5, 0x0b0e18, TIDAL_REVERSE, 2, 3, 1, 0, 7};
    const float data[] = {
        0, 1, 7, 2, NAN, 4, 4, INFINITY, 3, 6, 7, 3, 1, 2, -INFINITY, 6,
        5, 4, 2, 0, 7, 4, 5, 2, 1, 1, 3, 6, 7, NAN, 4, 0,
    };
    const uint32_t count = sizeof data / sizeof *data;
    tidal_brush b;
    memset(&b, 0, sizeof b);
    tidal_trace_plot sparse, p;
    CHECK(ui && tidal_trace_draw(ui, &top, small, sizeof small / sizeof *small, &opts, NULL, &sparse));
    CHECK(tidal_trace_draw(ui, &lane, data, count, NULL, &b, &p));
    CHECK(p.area.w == 8 && p.area.h == 2 && p.count == 32 && p.has_extent && p.min == 0 && p.max == 7);
    float v;
    CHECK(tidal_trace_value(&p, 4, 0, &v) && v == 5.5f);
    CHECK(tidal_trace_value(&p, 16, 1, &v) && v == 7);
    tidal_rect gap;
    uint32_t point[2], peak[2];
    tidal_sample_range cell, dot;
    CHECK(tidal_trace_band(&sparse, 2, 3, &gap) && tidal_trace_dot(&sparse, 1, 7, point));
    CHECK(tidal_trace_hit(&p, 6, 4, 0, &cell) && tidal_trace_hit(&p, 13, 16, 1, &dot));
    CHECK(tidal_trace_dot(&p, 10, data[10], peak));
    CHECK(printf("%u,%u,%u,%u,%u,%u,%u,%u,%u,%u", gap.x, gap.w, point[0], point[1],
                 cell.first, cell.end, dot.first, dot.end, peak[0], peak[1]) > 0 && putchar(0) != EOF);

    const uint32_t steps[][6] = {
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 6, 4},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_MOVE, 0, 8, 2},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_RELEASE, 0, 4, 4},
        {TIDAL_KEY, TIDAL_KEY_END, 0, TIDAL_SHIFT, 0, 0},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 5, 4},
        {TIDAL_KEY, TIDAL_KEY_ESCAPE, 0, 0, 0, 0},
    };
    const uint32_t pixels[][4] = {{65, 64, 10, 16}, {80, 32, 10, 16}, {40, 64, 10, 16}};
    for (size_t i = 0; i < sizeof steps / sizeof *steps; ++i) {
        uint32_t words[6];
        for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&steps[i][j]);
        uint32_t effect = tidal_brush_event(&b, words, i < 3 ? pixels[i] : NULL);
        CHECK(tidal_trace_draw(ui, &lane, data, count, NULL, &b, &p));
        tidal_rect band;
        CHECK(tidal_trace_band(&p, b.first, b.end, &band));
        CHECK(printf("%u,%u,%u,%u,%u,%u,%u", effect, b.first, b.end, b.cursor, b.dragging,
                     band.x, band.w) > 0 && putchar(0) != EOF);
        uint8_t bytes[256];
        uint32_t n = tidal_snapshot(ui, bytes, sizeof bytes);
        CHECK(n <= sizeof bytes);
        record(bytes, n);
        n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR);
        record(tidal_output(ui), n);
        CHECK(tidal_trace_draw(ui, &lane, data, count, NULL, &b, &p) && tidal_render(ui) == 0);
    }
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
