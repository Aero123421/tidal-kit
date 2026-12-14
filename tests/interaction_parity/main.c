#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <string.h>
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
    tidal_clear(ui, 0x101820);
    const tidal_rect parent = {1, 1, 7, 4}, local = {1, 1, 20, 8};
    tidal_rect child = tidal_subrect(parent, local);
    CHECK(child.x == 2 && child.y == 2 && child.w == 6 && child.h == 3);
    const tidal_rect none = tidal_inset(child, UINT32_MAX, UINT32_MAX);
    CHECK(none.x == 8 && none.y == 5 && !none.w && !none.h);
    const char name[] = "A海e\u0301B🌊", icon[] = "👩‍💻x";
    CHECK(tidal_text(ui, 8, 2, 4, "NEXT", 4, 0x90abc0, 0x101820, TIDAL_DIM) == 4);
    CHECK(tidal_text_in(ui, child, 0, 0, name, sizeof name - 1, 0x90abc0, 0x101820, TIDAL_DIM) == 5);
    CHECK(tidal_text_in(ui, child, 2, 1, icon, sizeof icon - 1, 0x90abc0, 0x101820, TIDAL_DIM) == 3);
    CHECK(!tidal_text_in(ui, child, 0, 3, name, sizeof name - 1, 0, 0, 0));
    const tidal_rect range = {2, 0, 8, 2}, half = {1, 0, 1, 1};
    tidal_rect highlight = tidal_subrect(child, range), cut = tidal_subrect(child, half);
    CHECK(!tidal_restyle(NULL, &highlight, 0, 0, 0, 0, 0));
    CHECK(!tidal_restyle(ui, NULL, 0, 0, 0, 0, 0));
    CHECK(!tidal_restyle(ui, &highlight, 0x1000000, 0, 255, 0, 0));
    CHECK(!tidal_restyle(ui, &highlight, 0, 0x1000000, 255, 0, 0));
    CHECK(!tidal_restyle(ui, &highlight, 0, 0, 256, 0, 0));
    CHECK(!tidal_restyle(ui, &highlight, 0, 0, 255, 64, 0));
    CHECK(!tidal_restyle(ui, &highlight, 0, 0, 255, 0, 64));
    CHECK(tidal_restyle(ui, &none, 0, 0, 255, 0, 0));
    uint8_t snap[256];
    uint32_t size = tidal_snapshot(ui, snap, sizeof snap);
    CHECK(size <= sizeof snap && fwrite(snap, 1, size, stdout) == size && putchar(0) != EOF);
    for (int i = 0; i < 3; ++i) {
        if (i == 1)
            CHECK(tidal_restyle(ui, &highlight, TIDAL_KEEP_COLOR, 0x407080, 128, TIDAL_UNDERLINE, TIDAL_DIM));
        if (i == 2)
            CHECK(tidal_restyle(ui, &cut, 0xff0000, TIDAL_KEEP_COLOR, 255, 0, 0));
        uint32_t n = tidal_render(ui);
        CHECK(n != TIDAL_RENDER_ERROR && (n == 0 || fwrite(tidal_output(ui), 1, n, stdout) == n));
        CHECK(putchar(0) != EOF);
    }
    tidal_theme t = TIDAL_THEME_DEFAULT;
    CHECK(!tidal_theme_from_colors(0, 0, 0, 0, NULL));
    CHECK(!tidal_theme_from_colors(0, 0, 0, 2, &t));
    CHECK(!tidal_theme_from_colors(0x808080, 0, 0xffffff, 1, &t));
    CHECK(!tidal_theme_from_colors(0, 0x1000000, 0, 0, &t));
    CHECK(t.bg == 0x0b0e18 && t.fg == 0xf2f1fc && t.selected == 0x24223d);
    for (uint32_t high = 0; high <= 1; ++high) {
        CHECK(tidal_theme_from_colors(0xfaf3e8, 0x414b60, 0xee7400, high, &t));
        CHECK(printf("%u,%u,%u,%u,%u,%u", t.bg, t.fg, t.muted, t.edge, t.accent, t.selected) > 0);
        CHECK(putchar(0) != EOF);
    }
    const tidal_rect bar = {1, 5, 10, 1};
    const tidal_hint entries[] = {
        {"Ctrl+E", 6, "export", 6, NULL, 0, 0},
        {"F2", 2, "保存", 6, "", 0, 3},
        {"?", 1, "help", 4, "", 0, 2},
    };
    const tidal_hint_style style = {1, TIDAL_RIGHT, 2, 0xf2f1fc, 0x0b0e18, TIDAL_BOLD, 0x959fbc, 0x0b0e18, 0};
    tidal_hint_span spans[3];
    CHECK(tidal_hints(NULL, &bar, entries, 3, &style, spans) == 2);
    CHECK(!spans[0].width && spans[1].x == 1 && spans[1].width == 7 && !spans[1].compact);
    CHECK(spans[2].x == 9 && spans[2].width == 1 && spans[2].compact);
    CHECK(tidal_hints(ui, &bar, entries, 3, &style, spans) == 2);
    CHECK(!spans[0].width && spans[1].x == 1 && spans[1].width == 7 && !spans[1].compact);
    CHECK(spans[2].x == 9 && spans[2].width == 1 && spans[2].compact);
    size = tidal_snapshot(ui, snap, sizeof snap);
    CHECK(size <= sizeof snap && fwrite(snap, 1, size, stdout) == size && putchar(0) != EOF);
    size = tidal_render(ui);
    CHECK(size && size != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, size, stdout) == size);
    CHECK(putchar(0) != EOF);
    CHECK(tidal_hints(ui, &bar, entries, 65, &style, spans) == UINT32_MAX);
    CHECK(tidal_hints(ui, &bar, NULL, 3, NULL, spans) == UINT32_MAX);
    tidal_hint invalid = {"a", 1, "\xff", 1, NULL, 0, 1};
    CHECK(tidal_hints(ui, &bar, &invalid, 1, NULL, spans) == UINT32_MAX);
    invalid.label_len = 1048576;
    CHECK(tidal_hints(ui, &bar, &invalid, 1, NULL, spans) == UINT32_MAX);
    CHECK(!tidal_render(ui) && spans[1].width == 7);
    const tidal_rect source = {2, 2, 6, 2}, full = {3, 1, 6, 2}, crop = {1, 4, 4, 2};
    tidal_rect bounds;
    tidal_layer *layer = tidal_layer_capture(ui, &source, &bounds);
    CHECK(layer && bounds.x == 2 && bounds.y == 2 && bounds.w == 6 && bounds.h == 2);
    CHECK(!tidal_layer_capture(NULL, &source, &bounds) && bounds.w == 6);
    CHECK(!tidal_layer_draw(layer, ui, &full, 0, 0, 2));
    CHECK(!tidal_render(ui));
    tidal_clear(ui, 0x101820);
    CHECK(tidal_text(ui, 0, 1, 12, "..海.....", 10, 0x90abc0, 0x101820, TIDAL_DIM) == 9);
    CHECK(tidal_text(ui, 0, 4, 12, "............", 12, 0x90abc0, 0x101820, TIDAL_DIM) == 12);
    CHECK(tidal_layer_draw(layer, ui, &full, 0, 0, 0));
    CHECK(tidal_layer_draw(layer, ui, &crop, 2, 0, 1));
    tidal_layer_destroy(layer);
    size = tidal_snapshot(ui, snap, sizeof snap);
    CHECK(size <= sizeof snap && fwrite(snap, 1, size, stdout) == size && putchar(0) != EOF);
    size = tidal_render(ui);
    CHECK(size && size != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, size, stdout) == size);
    CHECK(putchar(0) != EOF);
    tidal_clear(ui, 0x101820);
    const tidal_form_options options = {0, 6, TIDAL_FORM_INVALID, 0};
    const tidal_rect rows[2] = {{2, 1, 10, 2}, {1, 4, 11, 2}};
    for (unsigned i = 0; i < 2; ++i) {
        tidal_form_layout form;
        CHECK(tidal_form_row(ui, rows + i, (const uint8_t *)"名", 3, (const uint8_t *)"重複", 6, &options, NULL, &form));
        CHECK(form.stacked == 1 - i && form.height == 3 - i && !form.label_clipped && !form.message_clipped);
        tidal_rect input = tidal_subrect(rows[i], form.input);
        CHECK(tidal_text_in(ui, input, 0, 0, "Ada", 3, 0x90abc0, 0x101820, TIDAL_DIM) == 3);
    }
    size = tidal_snapshot(ui, snap, sizeof snap);
    CHECK(size <= sizeof snap && fwrite(snap, 1, size, stdout) == size && putchar(0) != EOF);
    size = tidal_render(ui);
    CHECK(size && size != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, size, stdout) == size);
    CHECK(putchar(0) != EOF);

    tidal_clear(ui, 0x101820);
    const tidal_rect strip = {1, 1, 10, 5}, parts[] = {{0, 0, 20, 4}, {0, 4, 20, 1}};
    const tidal_hint actions[] = {
        {"e\xcc\x81", 3, "編集", 6, NULL, 0, 0},
        {"海", 3, "Go", 2, "", 0, 0},
        {"?", 1, "Help", 4, NULL, 0, 0},
    };
    CHECK(tidal_theme_preset(TIDAL_PRESET_HARBOR, &t));
    tidal_hint_bar_options opts = {
        TIDAL_HINT_TOOLBAR, TIDAL_CENTER, 0, 1, 1, 1, 2, 0, 3, 1 << 2, 0,
        TIDAL_HINT_LABEL | TIDAL_HINT_DIVIDER | TIDAL_HINT_SURFACE,
        {0, 0, 0}, {0xabcdef, 0x123456, TIDAL_ITALIC},
        {t.muted, t.bg, TIDAL_REVERSE}, {0, 0, 0}, 1, 2, "·", 2, NULL, 0
    };
    CHECK(tidal_design_style(&t, TIDAL_ROLE_KEYCAP, TIDAL_STATE_FOCUSED, &opts.divider));
    for (unsigned p = 0; p < 2; ++p) {
        tidal_rect area = tidal_subrect(strip, parts[p]);
        tidal_hint_placement slots[3];
        tidal_hint_bar_layout layout;
        CHECK(tidal_hint_bar(ui, &area, actions, 3, &opts, &t, slots, &layout) == 3 - p);
        CHECK(layout.background == t.muted);
        CHECK(layout.variant == (p ? TIDAL_HINT_KEYCAPS : TIDAL_HINT_TOOLBAR));
        for (unsigned y = 0; y < area.h; ++y) {
            for (unsigned x = 0; x < area.w; ++x) {
                int target = '.';
                for (unsigned i = 0; i < 3; ++i) {
                    tidal_rect b = slots[i].bounds;
                    if (!slots[i].disabled && x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h)
                        target = '0' + i;
                }
                CHECK(putchar(target) != EOF);
            }
        }
        CHECK(putchar(0) != EOF);
    }
    const uint32_t reserve[] = {7};
    tidal_hint_bar_options playback;
    memset(&playback, 0, sizeof playback);
    playback.reserve = reserve;
    playback.reserve_len = 1;
    for (unsigned y = 0; y <= 6; y += 6) {
        const tidal_rect area = {0, y, 12, 1};
        const tidal_hint items[] = {
            {"P", 1, y ? "Pause" : "Play", y ? 5u : 4u, NULL, 0, 0},
            {"Q", 1, "", 0, NULL, 0, 0},
        };
        tidal_hint_placement slots[2];
        CHECK(tidal_hint_bar(ui, &area, items, 2, &playback, NULL, slots, NULL) == 2);
        CHECK(slots[0].bounds.w == (y ? 7u : 6u) && slots[1].bounds.x == 9);
    }
    size = tidal_snapshot(ui, snap, sizeof snap);
    CHECK(size <= sizeof snap && fwrite(snap, 1, size, stdout) == size && putchar(0) != EOF);
    size = tidal_render(ui);
    CHECK(size && size != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, size, stdout) == size);
    CHECK(putchar(0) != EOF);
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
