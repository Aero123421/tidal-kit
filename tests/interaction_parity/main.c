#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Interaction parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    uint32_t steps[][6] = {
        {TIDAL_KEY, TIDAL_KEY_RIGHT, 0, TIDAL_SHIFT, 0, 0},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 5, 2},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_MOVE, 0, 5, 2},
        {TIDAL_KEY, TIDAL_KEY_ESCAPE, 0, 0, 0, 0},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 1, 6},
        {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_RELEASE, 0, 1, 0},
    };
    const size_t count = sizeof steps / sizeof *steps;
    for (size_t i = 0; i < count; ++i)
        for (int j = 0; j < 6; ++j) steps[i][j] = tidal_read_word(&steps[i][j]);
    const uint32_t pixels[][4] = {{44, 34, 8, 16}, {47, 34, 8, 16}};
    const tidal_pane_map pane = {{3, 1, 8, 4}, 128, 32};
    double hit[2], cell[2], edge[2];
    CHECK(tidal_pane_pointer(&pane, steps[1], pixels[0], TIDAL_MAP_INSIDE, hit));
    CHECK(tidal_pane_project(&pane, hit[0], hit[1], cell));
    CHECK(tidal_pane_unproject(&pane, 11, 0, TIDAL_MAP_CLAMP, edge));
    CHECK(!tidal_pane_unproject(&pane, 11, 2, TIDAL_MAP_INSIDE, edge)); /* miss leaves edge intact */
    CHECK(printf("%g,%g,%g,%g,%d,%d", hit[0], hit[1], cell[0], cell[1], (int)edge[0], (int)edge[1]) > 0);
    CHECK(putchar(0) != EOF);

    tidal_ctx *ui = tidal_create(12, 7);
    tidal_slider h, v;
    const tidal_rect row = {3, 2, 11, 1}, column = {1, 1, 1, 8};
    CHECK(ui && tidal_slider_init(&h, 100, 25, 15) && tidal_slider_init(&v, 100, 25, 0));
    for (size_t i = 0; i < count; ++i) {
        tidal_slider *active = i < 4 ? &h : &v;
        const uint32_t *pixel = i == 1 || i == 2 ? pixels[i - 1] : NULL;
        uint32_t effect = tidal_slider_event(active, steps[i], pixel);
        CHECK(tidal_slider_draw(&h, ui, &row, TIDAL_COLUMNS, active == &h, NULL) == TIDAL_SLIDER_IGNORED);
        CHECK(tidal_slider_draw(&v, ui, &column, TIDAL_ROWS, active == &v, NULL) == TIDAL_SLIDER_IGNORED);
        CHECK(printf("%u,%u,%u", effect, active->value, active->dragging) > 0 && putchar(0) != EOF);
        uint8_t bytes[256];
        uint32_t n = tidal_snapshot(ui, bytes, sizeof bytes);
        CHECK(n <= sizeof bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
        n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, n, stdout) == n && putchar(0) != EOF);
    }
    for (int i = 0; i < 3; ++i) {
        uint32_t n = i < 2 ? tidal_render_inline(ui) : tidal_render(ui);
        CHECK(n != TIDAL_RENDER_ERROR && (n == 0 || fwrite(tidal_output(ui), 1, n, stdout) == n));
        CHECK(putchar(0) != EOF);
    }
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
