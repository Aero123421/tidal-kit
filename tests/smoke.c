/* cc -std=c11 -Iinclude tests/smoke.c -Lzig-out/lib -ltidal -o smoke */
#include <tidal.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Failed at line %d: %s\n", __LINE__, #expr); \
    status = 1; goto done; \
} } while (0)

static int check_palette(void);
static int check_diff(void);
static int check_filter(tidal_ctx *ui);
static int check_grid(tidal_ctx *ui);

int main(void) {
    tidal_ctx *ui = NULL;
    char *scratch = NULL;
    int status = 0;
    uint32_t n;
    const uint8_t *data;
    const char title[] = "A\xe6\xb5\xb7"; /* A + U+6D77 */
    CHECK(tidal_version() == TIDAL_ABI_VERSION);
    scratch = (char *)tidal_alloc(4);
    CHECK(scratch);
    memcpy(scratch, title, 4);
    CHECK(tidal_width(scratch, 4) == 3);
    ui = tidal_create(40, 8);
    CHECK(ui);
    {
        const tidal_rect bounds = {2, 3, 22, 10}, anchor = {3, 6, 3, 3};
        tidal_popup_options opts = {9, 5, TIDAL_BELOW, TIDAL_ALIGN_CENTER, 1, TIDAL_AROUND};
        tidal_popup popup;
        CHECK(tidal_place_popup(&bounds, &anchor, &opts, &popup));
        CHECK(popup.side == TIDAL_RIGHT_OF && popup.area.x == 7 && popup.area.y == 5);
        CHECK(popup.area.w == 9 && popup.area.h == 5);
        opts.policy = UINT32_MAX;
        CHECK(!tidal_place_popup(&bounds, &anchor, &opts, &popup));
        CHECK(popup.side == TIDAL_RIGHT_OF && popup.area.x == 7);
        opts.policy = TIDAL_FLIP;
        CHECK(tidal_place_popup(&bounds, &bounds, &opts, &popup));
        CHECK(popup.side == TIDAL_BELOW && !popup.area.w && !popup.area.h);
    }
    {
        double lch[3] = {1, 2, 3};
        uint32_t indexed[2] = {4, 5};
        CHECK(!tidal_oklch_from_rgb(0, NULL));
        CHECK(!tidal_oklch_from_rgb(0x1000000, lch));
        CHECK(lch[0] == 1 && lch[1] == 2 && lch[2] == 3);
        CHECK(!tidal_indexed_color(0, NULL));
        CHECK(!tidal_indexed_color(0x1000000, indexed));
        CHECK(indexed[0] == 4 && indexed[1] == 5);
        CHECK(tidal_indexed_color(0x818181, indexed) == 1);
        CHECK(indexed[0] == 244 && indexed[1] == 0x808080);
        CHECK(tidal_oklch_from_rgb(0xffffff, lch) == 1);
        CHECK(lch[0] == 1 && lch[1] == 0 && lch[2] == 0);
        CHECK(tidal_oklch_from_rgb(0x0000ff, lch) == 1);
        CHECK(lch[2] > 264 && lch[2] < 265);
        CHECK(tidal_oklch_to_rgb(lch[0], lch[1], lch[2]) == 0x0000ff);
        /* Blue is in gamut beyond a gap on the same ray. */
        CHECK(tidal_oklch_max_chroma(lch[0], lch[2]) < 0.28);
        CHECK(!tidal_oklch_in_gamut(lch[0], 0.28, lch[2]));
        CHECK(tidal_oklch_in_gamut(lch[0], lch[1], lch[2]) == 1);
        const double edge = tidal_oklch_max_chroma(0.6, -270);
        CHECK(edge > 0.122614 && edge < 0.122615);
        CHECK(tidal_oklch_to_rgb(0.6, 0.2, 450) == 0x9d7c00);
        CHECK(tidal_oklch_to_rgb(0.5, NAN, 90) == 0x636363);
        CHECK(!tidal_oklch_in_gamut(0.5, 0, NAN));
        CHECK(tidal_oklch_max_chroma(0.5, NAN) == tidal_oklch_max_chroma(0.5, 0));
    }
    {
        const uint32_t stops[2] = {0, 0xffffff};
        const char text[] = "abcd海e\r\nz";
        const tidal_rect clip = {37, 5, 10, 2};
        uint32_t cell[14], ramp[3] = {0, 0, 0};
        CHECK(tidal_contrast_ratio(0, 0xffffff, 0) == 21.0);
        CHECK(tidal_contrast_ratio(0, 0xffffff, 2) == 0.0);
        CHECK(tidal_color_ink(0, 0, 0xffffff, 1) == 0xffffff);
        CHECK(tidal_color_ink(0, 0, 0xffffff, 99) == TIDAL_RENDER_ERROR);
        CHECK(tidal_color_scale(stops, 2, ramp, 3));
        CHECK(!tidal_color_scale(stops, 257, ramp, 3));
        CHECK(ramp[0] == 0 && ramp[1] == 0x636363 && ramp[2] == 0xffffff);
        CHECK(tidal_wrapped_height(text, sizeof text - 1, 3, 99, TIDAL_WRAP_GLYPH) == 4);
        CHECK(tidal_wrapped_height("海\r\n", 5, 1, 99, TIDAL_WRAP_WORD) == 1);
        CHECK(tidal_wrapped_text(ui, &clip, text, sizeof text - 1, 1, TIDAL_WRAP_GLYPH, 1, 2, TIDAL_BOLD) == 2);
        CHECK(tidal_wrapped_text(ui, &clip, "x", 1, 0, 99, 0, 0, 0) == TIDAL_RENDER_ERROR);
        CHECK(tidal_cell_at(ui, 37, 5, cell) && cell[0] == 'd');
        CHECK(tidal_cell_at(ui, 38, 5, cell) && cell[0] == 0x6d77 && cell[10] == 2);
        CHECK(cell[11] == 1 && cell[12] == 2 && cell[13] == TIDAL_BOLD);
        CHECK(tidal_cell_at(ui, 39, 5, cell) && cell[10] == 0);
        CHECK(tidal_cell_at(ui, 37, 6, cell) && cell[0] == 'e');
        CHECK(tidal_cell_at(ui, 37, 7, cell) && cell[0] == ' ');
        tidal_clear(ui, 0);
    }
    {
        const char raw[] = "\033[2J\033[1;38;2;17;34;51mA\t\xe6\xb5\xb7\033[mB\nx";
        uint32_t cell[14] = {0}, cursor[2] = {0};
        CHECK(tidal_ansi_width(raw, sizeof raw - 1, 4) == 7);
        CHECK(tidal_ansi_width(NULL, 1, 4) == TIDAL_RENDER_ERROR);
        CHECK(tidal_ansi_line(ui, 0, 0, 8, raw, sizeof raw - 1, 1, 2, 0, 4, 4, TIDAL_ANSI_ALL) == 3);
        CHECK(tidal_cell_at(ui, 0, 0, cell));
        CHECK(cell[0] == 0x6d77 && cell[1] == 0 && cell[10] == 2);
        CHECK(cell[11] == 0x112233 && cell[12] == 2 && cell[13] == TIDAL_BOLD);
        CHECK(tidal_cell_at(ui, 1, 0, cell) && !cell[0] && !cell[10]);
        CHECK(!tidal_text_cursor(ui, cursor));
        CHECK(tidal_set_text_cursor(ui, 1, 2, 1));
        CHECK(!tidal_set_text_cursor(ui, 0, 8, 1));
        CHECK(tidal_text_cursor(ui, cursor) && cursor[0] == 1 && cursor[1] == 2);
        tidal_clear(ui, 0);
        CHECK(!tidal_text_cursor(ui, cursor));
    }
    tidal_clear(ui, 0x101118);
    tidal_panel(ui, 0, 0, 40, 8, 0x8090cc, 0x101118);
    tidal_fill(ui, 2, 2, 30, 1, '.', 0xabcdef, 0x101118, TIDAL_DIM);
    CHECK(tidal_text(ui, 2, 1, 30, scratch, 4, 0xffffff, 0x101118,
                     TIDAL_BOLD | TIDAL_ITALIC) == 3);
    tidal_line(ui, 4, 12, 68, 19, 0xff9988);
    tidal_progress(ui, 2, 6, 35, 750, 0x55ddff, 0x101118);
    {
        const uint32_t size = tidal_snapshot(ui, NULL, 0);
        uint8_t plain[2048];
        CHECK(size > 0 && size < sizeof plain);
        CHECK(tidal_snapshot(ui, plain, sizeof plain) == size);
        plain[size] = 0;
        CHECK(strstr((const char *)plain, title) != NULL);
    }
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
    data = tidal_output(ui);
    CHECK(data && memchr(data, 'A', n));
    CHECK(tidal_render(ui) == 0);
    tidal_invalidate(ui);
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
    CHECK(tidal_resize(ui, 8193, 1) == 0);
    CHECK(tidal_resize(ui, 20, 4) == 1);
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
    {
        const tidal_bar bars[] = {{10, 5, 0}, {0, 2, 0}, {1, 1, 1}, {0, 0, 0}};
        const tidal_rect area = {17, 1, 10, 5};
        const tidal_bar_options opts = {2, 1, 1};
        tidal_plot plot;
        tidal_rect band;
        tidal_bar_range hit;
        CHECK(!tidal_diverging_bars(ui, &area, NULL, 1, NULL, &plot));
        CHECK(!tidal_diverging_bars(ui, &area, bars, 131073, NULL, &plot));
        CHECK(tidal_diverging_bars(ui, &area, bars, 4, &opts, &plot));
        CHECK(plot.columns == 3 && plot.count == 4 && plot.area.h == 3);
        CHECK(tidal_plot_at(&plot, 17, plot.axis, &hit));
        CHECK(!tidal_plot_at(&plot, 16, plot.axis, &hit));
        CHECK(hit.first == 0 && hit.end == 2);
        CHECK(tidal_plot_band(&plot, 1, &band) && band.x == 17 && band.w == 1);
        CHECK(!tidal_plot_band(&plot, 4, &band));
        CHECK(tidal_diverging_bars(ui, &area, NULL, 0, NULL, &plot));
        CHECK(!plot.columns && !tidal_plot_at(&plot, 17, 2, &hit));
    }
    CHECK(check_palette() == 0);
    CHECK(check_diff() == 0);
    CHECK(check_filter(ui) == 0);
    CHECK(check_grid(ui) == 0);
done:
    if (ui) tidal_destroy(ui);
    if (scratch) tidal_free(scratch, 4);
    return status;
}

/* A rejected layout or label batch leaves the display and pending ticket
 * intact. Deliberately use UINT32_MAX rows and an offset child viewport. */
static int check_grid(tidal_ctx *ui) {
    const uint32_t widths[] = {4, 6};
    const tidal_rect area = {3, 2, 100, 8};
    const uint8_t labels[] = "A" "B" "C" "42";
    const uint32_t offsets[] = {0, 1, 2, 3, 5}, wrong[] = {0, 1, 4, 3, 5};
    const uint32_t align[] = {TIDAL_LEFT, TIDAL_RIGHT}, bad_align[] = {0, 3};
    const uint32_t enter[] = {TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0};
    const uint32_t invalid[] = {TIDAL_KEY, TIDAL_KEY_ENTER, 0, 8, 0, 0};
    tidal_grid *g = NULL;
    tidal_grid_frame frame;
    tidal_grid_span spans[2];
    tidal_grid_state state;
    tidal_grid_effect effect;
    uint32_t cell[14], ticket;
    int status = 0;
    CHECK(!tidal_grid_create(1, NULL, 1, 0));
    CHECK(!tidal_grid_create(1, widths, 257, 0));
    g = tidal_grid_create(UINT32_MAX, widths, 2, 1);
    CHECK(g && !tidal_grid_freeze(g, 3) && !tidal_grid_select(g, 0, 0, 2));
    CHECK(!tidal_grid_set_width(g, 0, 0) && tidal_grid_width(g, 0) == 4);
    CHECK(!tidal_grid_set_sort(g, 1, 3) && tidal_grid_set_sort(g, 1, TIDAL_GRID_DESCENDING));
    CHECK(tidal_grid_select(g, UINT32_MAX - 1, 1, 1));
    CHECK(tidal_grid_get_state(g, &state) && state.row_end == UINT32_MAX &&
          state.row_start == 0 && state.column_end == 2 && state.order == TIDAL_GRID_DESCENDING);
    CHECK(!tidal_grid_begin(g, ui, &area, &frame, spans, 1));
    CHECK(tidal_grid_begin(g, ui, &area, &frame, spans, 2));
    CHECK(frame.end == UINT32_MAX && frame.end - frame.first == 1 &&
          frame.count == 2 && spans[1].x == 8 && frame.body.h == 1);
    ticket = frame.ticket;
    tidal_clear(ui, 0x223344);
    CHECK(!tidal_grid_paint(g, ui, ticket, labels, 5, wrong, 4, align, 1, NULL));
    CHECK(!tidal_grid_paint(g, ui, ticket, labels, 5, offsets, 4, bad_align, 1, NULL));
    CHECK(!tidal_grid_paint(g, ui, ticket, NULL, 5, offsets, 4, align, 1, NULL));
    CHECK(!tidal_grid_paint(g, ui, ticket, labels, 5, offsets, UINT32_MAX, NULL, 1, NULL));
    CHECK(tidal_cell_at(ui, 3, 2, cell) && cell[12] == 0x223344);
    CHECK(tidal_grid_paint(g, ui, ticket, labels, 5, offsets, 4, align, 1, NULL));
    CHECK(!tidal_grid_commit(g, ticket));
    CHECK(tidal_cell_at(ui, 3, 2, cell) && cell[0] == 'A');
    CHECK(tidal_cell_at(ui, 13, 3, cell) && cell[0] == '2');
    CHECK(tidal_cell_at(ui, 2, 2, cell) && cell[12] == 0x223344);
    CHECK(tidal_grid_event(g, invalid, &effect) == UINT32_MAX);
    CHECK(tidal_grid_event(g, enter, &effect) == TIDAL_GRID_ACTIVATE);
    CHECK(effect.row == UINT32_MAX - 1 && effect.column == 1);
    CHECK(tidal_grid_begin(g, NULL, &area, &frame, spans, 2));
    CHECK(!tidal_grid_paint(g, ui, frame.ticket, NULL, 0, NULL, 0, NULL, 0, NULL));
    CHECK(tidal_grid_set_rows(g, 0) && !tidal_grid_commit(g, frame.ticket));
    CHECK(tidal_grid_event(g, enter, &effect) == TIDAL_GRID_IGNORED);
done:
    tidal_grid_destroy(g);
    return status;
}

/* Keep the application records in C. Only matching row numbers cross back. */
static int check_filter(tidal_ctx *ui) {
    const uint8_t labels[] = "海Kſ" "bus" "\0KS";
    const uint32_t offsets[] = {0, 8, 11, 14};
    const uint32_t enter[6] = {TIDAL_KEY, TIDAL_KEY_ENTER};
    const tidal_rect area = {1, 2, 12, 1};
    uint32_t hit[2], rows[3] = {42, 42, 42}, state[4];
    uint8_t query[6] = {0};
    int status = 0;
    tidal_field *field = tidal_field_create(NULL, 0, sizeof query);
    CHECK(field);
    CHECK(tidal_field_insert(field, (const uint8_t *)"ks", 2) == TIDAL_FIELD_EDITED);
    CHECK(tidal_field_event(field, enter) == TIDAL_FIELD_SUBMITTED);
    CHECK(tidal_field_draw(field, ui, &area, NULL, 0, 1, NULL));
    CHECK(tidal_text_cursor(ui, hit) && hit[0] == 3 && hit[1] == 2);
    CHECK(tidal_field_text(field, query, sizeof query) == 2);
    CHECK(tidal_filter(labels, 14, offsets, 3, query, 2, rows, 1) == 2);
    CHECK(rows[0] == 0 && rows[1] == 42);
    CHECK(tidal_filter(labels, 14, offsets, 3, query, 2, rows, 3) == 2);
    CHECK(rows[1] == 2 && rows[2] == 42);
    CHECK(tidal_find(labels, offsets[1], query, 2, hit) == 1);
    CHECK(hit[0] == 3 && hit[1] == 8);
    CHECK(!tidal_field_set(field, (const uint8_t *)"a\n", 2));
    CHECK(tidal_field_state(field, state) && state[0] == 2 && state[3] == 1);
    CHECK(tidal_field_event(field, enter) == TIDAL_FIELD_REJECTED);
    CHECK(tidal_field_set(field, NULL, 0));
    CHECK(tidal_field_event(field, enter) == TIDAL_FIELD_SUBMITTED);
done:
    tidal_field_destroy(field);
    return status;
}

/* The static archive test stages just this source file and tidal.h. */
static int check_frame(tidal_ctx *ui, char *plain, uint32_t capacity) {
    int status = 0;
    uint32_t n = tidal_snapshot(ui, NULL, 0);
    CHECK(n > 0 && n < capacity);
    plain[0] = '~';
    CHECK(tidal_snapshot(ui, (uint8_t *)plain, n - 1) == n && plain[0] == '~');
    CHECK(tidal_snapshot(ui, (uint8_t *)plain, n) == n);
    plain[n] = 0;
    CHECK(!strchr(plain, '\x1b'));
    n = tidal_render(ui);
    CHECK(n && n != TIDAL_RENDER_ERROR && tidal_output(ui));
    CHECK(tidal_render(ui) == 0);
done:
    return status;
}

static uint32_t paste(tidal_palette *palette, const char *text) {
    if (tidal_palette_event(palette, (uint32_t[6]){TIDAL_PASTE_BEGIN}) != TIDAL_COMMAND_IGNORED)
        return UINT32_MAX;
    for (; *text; text++) {
        const uint32_t byte[6] = {TIDAL_PASTE_BYTE, 0, (uint8_t)*text};
        if (tidal_palette_event(palette, byte) != TIDAL_COMMAND_IGNORED)
            return UINT32_MAX;
    }
    return tidal_palette_event(palette, (uint32_t[6]){TIDAL_PASTE_END});
}

static int check_palette(void) {
    /* Duplicate titles, distinct aliases and only one enabled match. */
    uint8_t registry[] = "Other\0\0\0\0"
                         "表示 🌊\0Alt+S\0\0Équipe\0海辺\0\0"
                         "表示 🌊\0\0接続が必要\0Σχέδιο\0\0";
    const uint8_t bad[] = "Bad\nTitle\0\0\0\0";
    const char query[] = "éq 海";
    const uint32_t size = sizeof query - 1;
    const uint32_t enter[6] = {TIDAL_KEY, TIDAL_KEY_ENTER};
    const tidal_rect area = {1, 0, 40, 6};
    uint8_t out[sizeof query] = {0xff};
    char plain[2048], large[1026];
    int status = 0;
    tidal_ctx *ui = tidal_create(42, 6);
    tidal_palette *palette = tidal_palette_create(NULL, 0);
    CHECK(ui && palette);
    CHECK(!tidal_palette_count(palette) && !tidal_palette_selected(palette));
    CHECK(tidal_palette_event(palette, enter) == TIDAL_COMMAND_IGNORED);
    tidal_palette_destroy(palette);
    palette = tidal_palette_create(registry, sizeof registry - 1);
    CHECK(!tidal_palette_create(registry, sizeof registry - 2));
    CHECK(!tidal_palette_create(bad, sizeof bad - 1));
    CHECK(!tidal_palette_create((const uint8_t *)"\xff\0\0\0\0", 5));
    memset(registry, 0, sizeof registry); /* The palette owns its copy. */
    CHECK(palette && tidal_palette_count(palette) == 3 && tidal_palette_selected(palette) == 1);
    CHECK(tidal_palette_draw(palette, ui, &area, NULL));
    CHECK(check_frame(ui, plain, sizeof plain) == 0);
    CHECK(strstr(plain, "表示 🌊") && strstr(plain, "Alt+S"));

    CHECK(paste(palette, query) == TIDAL_COMMAND_CHANGED);
    CHECK(tidal_palette_count(palette) == 1);
    CHECK(tidal_palette_query(palette, out, size - 1) == size && out[0] == 0xff);
    CHECK(tidal_palette_query(palette, out, size) == size && !memcmp(out, query, size));
    CHECK(tidal_palette_event(palette, enter) == TIDAL_COMMAND_CHOSEN);
    CHECK(tidal_palette_selected(palette) == 2);
    CHECK(paste(palette, "\xff") == TIDAL_COMMAND_REJECTED);
    CHECK(tidal_palette_event(palette, enter) == TIDAL_COMMAND_REJECTED);
    CHECK(tidal_palette_query(palette, out, size) == size && !memcmp(out, query, size));

    tidal_palette_reset(palette);
    CHECK(paste(palette, "σχέ") == TIDAL_COMMAND_CHANGED);
    CHECK(tidal_palette_event(palette, enter) == TIDAL_COMMAND_DISABLED);
    CHECK(tidal_palette_selected(palette) == 3);
    CHECK(tidal_palette_draw(palette, ui, &area, NULL));
    CHECK(check_frame(ui, plain, sizeof plain) == 0);
    CHECK(strstr(plain, "接続が必要"));
    CHECK(tidal_palette_event(palette, (uint32_t[6]){999}) == UINT32_MAX);
    CHECK(tidal_palette_event(palette, (uint32_t[6]){TIDAL_KEY, TIDAL_KEY_ESCAPE}) == TIDAL_COMMAND_CANCELLED);

    tidal_palette_reset(palette);
    memset(large, 'a', sizeof large);
    large[1025] = 0;
    CHECK(paste(palette, large) == TIDAL_COMMAND_REJECTED);
    CHECK(tidal_palette_query(palette, NULL, 0) == 0);
    large[1024] = 0;
    CHECK(paste(palette, large) == TIDAL_COMMAND_CHANGED);
    CHECK(tidal_palette_query(palette, NULL, 0) == 1024);
done:
    if (palette) tidal_palette_destroy(palette);
    if (ui) tidal_destroy(ui);
    return status;
}

static int readable(tidal_ctx *ui, uint32_t w, uint32_t h) {
    uint32_t cell[14], count = 0;
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            if (!tidal_cell_at(ui, x, y, cell)) return 0;
            if (cell[0] <= ' ' || cell[0] >= 0x7f) continue;
            ++count;
            for (uint32_t mode = 0; mode < 2; ++mode)
                if (tidal_contrast_ratio(cell[11], cell[12], mode) < 7) return 0;
        }
    }
    return count > 20;
}

static int check_diff(void) {
    uint8_t patch[] = "--- a/海\n+++ b/海\n"
                      "@@ -1,2 +1,3 @@\n 同じ\n-古い\n+新しい 🌊\n+extra\n"
                      "\\ No newline at end of file\n"
                      "@@ -9 +10 @@\n-x\n+0123456789012345678901234567890123456789終\n";
    const uint8_t broken[] = "@@ -1 +1 @@\n-a\n";
    const uint32_t widths[] = {71, 72, 71, 72};
    const uint32_t down[6] = {TIDAL_KEY, TIDAL_KEY_DOWN};
    const tidal_rect area = {0, 0, 72, 11};
    char plain[4096];
    int status = 0;
    tidal_diff_info info;
    tidal_diff_row row;
    tidal_ctx *ui = tidal_create(71, 11);
    tidal_diff *diff = tidal_diff_create(NULL, 0);
    CHECK(ui && diff && tidal_diff_get_info(diff, &info));
    CHECK(!info.selected && !info.hunk && !info.rows);
    CHECK(!tidal_diff_get_row(diff, 1, &row));
    tidal_diff_destroy(diff);
    diff = tidal_diff_create(patch, sizeof patch - 1);
    memset(patch, 0, sizeof patch);
    CHECK(!tidal_diff_create(broken, sizeof broken - 1));
    CHECK(!tidal_diff_create((const uint8_t *)"\xff", 1));
    CHECK(diff && tidal_diff_get_info(diff, &info));
    CHECK(info.files == 1 && info.hunks == 2 && info.rows == 9);
    CHECK(info.deletions == 2 && info.additions == 3);
    CHECK(tidal_diff_get_row(diff, info.selected, &row) && row.kind == TIDAL_DIFF_HEADER);
    CHECK(row.hunk == 1 && !row.old_line && !row.new_line);
    CHECK(row.path_len == sizeof("b/海") - 1 && memcmp(row.path, "b/海", row.path_len) == 0);
    CHECK(tidal_diff_get_row(diff, 2, &row) && row.kind == TIDAL_DIFF_CONTEXT);
    CHECK(row.old_line == 1 && row.new_line == 1);
    CHECK(tidal_diff_get_row(diff, 6, &row) && row.kind == TIDAL_DIFF_NOTE);
    CHECK(row.text_len > 0 && row.text[0] == '\\' && !row.old_line && !row.new_line);
    CHECK(tidal_diff_get_row(diff, 9, &row) && row.hunk == 2 && row.new_line == 10);
    CHECK(!tidal_diff_get_row(diff, 0, &row) && !tidal_diff_get_row(diff, UINT32_MAX, &row));
    CHECK(!tidal_diff_get_row(diff, 10, &row) && !tidal_diff_get_row(NULL, 1, &row));
    CHECK(!tidal_diff_get_row(diff, 1, NULL) && row.hunk == 2 && row.new_line == 10);
    CHECK(tidal_diff_get_info(diff, &info) && info.selected == 1);
    CHECK(!tidal_diff_get_info(diff, NULL));
    CHECK(!tidal_diff_set_split(diff, 2));
    CHECK(tidal_diff_event(diff, (uint32_t[6]){0}) == UINT32_MAX);

    CHECK(!tidal_diff_select_at(diff, 4, 3));
    CHECK(!tidal_diff_draw_dusk(diff, NULL, &area));
    CHECK(!tidal_diff_draw_dusk(diff, ui, NULL));
    {
        const char doc[] = "## Guide\nRead `help`\n```rust\nlet item = open(42, \"map\"); // note\n```";
        const tidal_theme presets[] = {TIDAL_THEME_HIGH_CONTRAST_LIGHT, TIDAL_THEME_HIGH_CONTRAST_DARK};
        for (unsigned i = 0; i < 2; ++i) {
            CHECK(tidal_markdown(ui, &area, doc, sizeof doc - 1, 0, &presets[i]) == 5);
            CHECK(readable(ui, 71, 5));
            CHECK(tidal_diff_draw(diff, ui, &area, &presets[i]));
            CHECK(readable(ui, 71, 11));
        }
    }

    /* Select the addition in unified mode. The clipped width determines
     * whether it shares a display row with the preceding deletion. */
    CHECK(tidal_diff_set_split(diff, 1));
    CHECK(tidal_diff_draw(diff, ui, &area, NULL));
    for (int i = 0; i < 3; i++)
        CHECK(tidal_diff_event(diff, down) == 1);
    for (size_t i = 0; i < sizeof widths / sizeof widths[0]; i++) {
        CHECK(tidal_resize(ui, widths[i], area.h));
        CHECK(tidal_diff_draw(diff, ui, &area, NULL));
        CHECK(tidal_diff_get_info(diff, &info));
        CHECK(info.selected == 4 && info.hunk == 1 && info.split == (widths[i] == 72));
        CHECK(check_frame(ui, plain, sizeof plain) == 0);
        CHECK(strstr(plain, "b/海") && strstr(plain, "古い") && strstr(plain, "新しい 🌊"));
        CHECK(strstr(plain, "No newline") && (strstr(plain, "│") != NULL) == info.split);
    }

    CHECK(tidal_diff_event(diff, (uint32_t[6]){TIDAL_KEY, TIDAL_KEY_CHAR, 'n'}) == 1);
    CHECK(tidal_diff_event(diff, (uint32_t[6]){TIDAL_KEY, TIDAL_KEY_RIGHT}) == 1);
    CHECK(tidal_diff_draw(diff, ui, &area, NULL));
    CHECK(tidal_diff_get_info(diff, &info));
    CHECK(info.hunk == 2 && info.selected == 7 && info.offset == 8);
    CHECK(check_frame(ui, plain, sizeof plain) == 0);
    CHECK(tidal_diff_event(diff, (uint32_t[6]){TIDAL_KEY, TIDAL_KEY_CHAR, 'p'}) == 1);
    CHECK(tidal_diff_set_split(diff, 0));
    CHECK(tidal_diff_event(diff, down) == 1);
    CHECK(tidal_diff_draw(diff, ui, &area, NULL));
    CHECK(tidal_diff_get_info(diff, &info));
    CHECK(!info.split && !info.offset && info.selected == 2 && info.hunk == 1);

    /* Restore a saved row, then wrap backwards into the right pane. */
    CHECK(tidal_diff_set_split(diff, 1));
    CHECK(tidal_diff_select_row(diff, info.selected));
    CHECK(!tidal_diff_select_row(diff, 0));
    CHECK(!tidal_diff_select_row(diff, info.rows + 1));
    CHECK(tidal_diff_find(diff, (const uint8_t *)"終", sizeof "終" - 1, 1) == 1);
    CHECK(tidal_diff_draw(diff, ui, &area, NULL));
    CHECK(tidal_diff_get_info(diff, &info));
    CHECK(info.split && info.offset && info.selected == info.rows && info.hunk == 2);
    CHECK(check_frame(ui, plain, sizeof plain) == 0 && strstr(plain, "終"));
    CHECK(tidal_diff_find(diff, NULL, 1, 0) == UINT32_MAX);
    CHECK(tidal_diff_find(diff, (const uint8_t *)"@@", 2, 0) == 0);
    CHECK(tidal_diff_find(diff, (const uint8_t *)"EXTRA", 5, 0) == 1);
    tidal_diff_clear_match(diff);
    CHECK(tidal_diff_get_info(diff, &info) && info.selected == 5 && !info.offset);

    CHECK(tidal_diff_draw_dusk(diff, ui, &area));
    {
        uint32_t n = tidal_render(ui);
        CHECK(n && n < sizeof plain && tidal_output(ui));
        memcpy(plain, tidal_output(ui), n);
        plain[n] = 0;
        CHECK(strstr(plain, "38;2;114;229;188")); /* Dusk addition */
    }
    CHECK(tidal_diff_select_at(diff, 5, 3));
    CHECK(tidal_diff_get_info(diff, &info) && info.selected == 3);
    CHECK(tidal_diff_get_row(diff, info.selected, &row) && row.kind == TIDAL_DIFF_REMOVED);
    CHECK(row.old_line == 2 && !row.new_line);
    CHECK(tidal_diff_select_at(diff, 60, 3));
    CHECK(!tidal_diff_select_at(diff, area.w, 3));
    CHECK(tidal_diff_get_info(diff, &info) && info.selected == 4);
    CHECK(tidal_diff_get_row(diff, info.selected, &row) && row.kind == TIDAL_DIFF_ADDED);
    CHECK(!row.old_line && row.new_line == 2);
    CHECK(row.text_len == sizeof("新しい 🌊") - 1 && memcmp(row.text, "新しい 🌊", row.text_len) == 0);
done:
    if (diff) tidal_diff_destroy(diff);
    if (ui) tidal_destroy(ui);
    return status;
}
