#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <tidal.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "grid client line %d: %s\n", __LINE__, #expr); return 1; \
} } while (0)

int main(void) {
    const uint32_t widths[] = {3, 6, 5, 4};
    const uint32_t align[] = {TIDAL_LEFT, TIDAL_LEFT, TIDAL_CENTER, TIDAL_RIGHT};
    const char *headers[] = {"ID", "Name", "Type", "N"};
    const char *cells[] = {"7", "海e\u0301", "π", "42"};
    const tidal_theme dusk = {0x101321, 0xe5e8f4, 0x9da8ca, 0x343e59, 0xffc18f, 0x252c45};
    const tidal_rect area = {2, 1, 80, 12};
    const uint32_t sizes[][2] = {{24, 5}, {11, 5}, {3, 2}};
    tidal_ctx *ui = tidal_create(24, 5);
    tidal_grid *grid = tidal_grid_create(UINT32_MAX, widths, 4, 1);
    CHECK(grid && ui);
    tidal_grid_effect out;
    const uint32_t enter[6] = {TIDAL_KEY, TIDAL_KEY_ENTER};

    for (unsigned i = 0; i < 3; ++i) {
        CHECK(tidal_resize(ui, sizes[i][0], sizes[i][1]));
        tidal_grid_frame f;
        tidal_grid_span spans[4];
        CHECK(tidal_grid_begin(grid, ui, &area, &f, spans, 4));
        uint8_t text[512];
        uint32_t offsets[17] = {0}, count = 0;
        for (uint32_t y = 0; y < f.header.h + (f.end - f.first); ++y) {
            for (uint32_t j = 0; j < f.count; ++j) {
                uint32_t col = spans[j].column;
                CHECK(count < 16 && col < 4);
                const char *label = y < f.header.h ? headers[col] : cells[col];
                if (y >= f.header.h)
                    printf("%" PRIu32 ":%" PRIu32 " ", f.first + (y - f.header.h), col);
                memcpy(text + offsets[count], label, strlen(label));
                offsets[count + 1] = offsets[count] + (uint32_t)strlen(label);
                ++count;
            }
        }
        CHECK(tidal_grid_paint(grid, ui, f.ticket, text, offsets[count], offsets,
                               count, align, i != 1, &dusk));
        putchar(0);
        tidal_rect cursor;
        CHECK(tidal_grid_cursor_bounds(grid, &cursor));
        printf("%" PRIu32 ",%" PRIu32 ",%" PRIu32 ",%" PRIu32, cursor.x, cursor.y, cursor.w, cursor.h);
        putchar(0);
        uint32_t n = tidal_snapshot(ui, text, sizeof text);
        CHECK(n && n <= sizeof text && fwrite(text, 1, n, stdout) == n);
        putchar(0);
        n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR && fwrite(tidal_output(ui), 1, n, stdout) == n);
        putchar(0);
        if (i == 0) {
            const uint32_t sort[6] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 19, 1};
            const uint32_t press[6] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 2, 2};
            const uint32_t end[6] = {TIDAL_KEY, TIDAL_KEY_END, 0, TIDAL_CTRL | TIDAL_SHIFT};
            CHECK(tidal_grid_event(grid, sort, &out) == TIDAL_GRID_SORT);
            CHECK(out.column == 3 && out.value == TIDAL_GRID_ASCENDING);
            CHECK(tidal_grid_set_sort(grid, out.column, out.value));
            CHECK(tidal_grid_event(grid, press, &out) == TIDAL_GRID_IGNORED);
            CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);
            CHECK(tidal_grid_select(grid, 0, 0, 0));
            CHECK(tidal_grid_event(grid, end, &out) == TIDAL_GRID_CHANGED);
        }
    }
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_ACTIVATE);
    CHECK(out.row == UINT32_MAX - 1 && out.column == 3);
    /* Reject Enter after a failed replacement, even without a pointer event.
     * Keep outputs intact when recovery needs a new frame. */
    tidal_rect cell = {71, 29, 5, 7};
    CHECK(tidal_grid_set_rows(grid, UINT32_MAX));
    CHECK(!tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);
    tidal_grid_frame f;
    tidal_grid_span spans[4];
    CHECK(tidal_grid_begin(grid, ui, &area, &f, spans, 4));
    CHECK(!tidal_grid_paint(grid, ui, f.ticket, NULL, 0, NULL, 0, NULL, 1, NULL));
    CHECK(!tidal_grid_cursor_bounds(grid, &cell));
    CHECK(!tidal_grid_cursor_bounds(NULL, &cell));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);
    const tidal_rect hidden = {2, 1, 0, 1};
    CHECK(tidal_grid_begin(grid, ui, &hidden, &f, spans, 4));
    CHECK(tidal_grid_commit(grid, f.ticket));
    CHECK(!tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);
    CHECK(cell.x == 71 && cell.y == 29 && cell.w == 5 && cell.h == 7);
    CHECK(tidal_grid_begin(grid, ui, &area, &f, spans, 4));
    const uint32_t offsets[] = {0, 1};
    CHECK(tidal_grid_paint(grid, ui, f.ticket, (const uint8_t *)"7", 1, offsets, 1, NULL, 1, NULL));
    CHECK(!tidal_grid_cursor_bounds(grid, NULL));
    CHECK(tidal_grid_cursor_bounds(grid, &cell));
    CHECK(cell.x == 2 && cell.y == 1 && cell.w == 1 && cell.h == 1);
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_ACTIVATE);

    /* A ticket belongs to one surface at one size, even if a later resize
     * happens to restore the exact same dimensions. */
    const uint32_t click[6] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 2, 1};
    const uint32_t home[6] = {TIDAL_KEY, TIDAL_KEY_HOME};
    CHECK(tidal_resize(ui, 3, 2) && !tidal_resize(ui, 0, 2));
    CHECK(tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_ACTIVATE);
    CHECK(tidal_grid_begin(grid, ui, &area, &f, spans, 4));
    CHECK(tidal_resize(ui, 4, 3) && tidal_resize(ui, 3, 2));
    CHECK(!tidal_grid_commit(grid, f.ticket));
    CHECK(!tidal_grid_paint(grid, ui, f.ticket, (const uint8_t *)"7", 1, offsets, 1, NULL, 1, NULL));
    CHECK(!tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, click, &out) == TIDAL_GRID_IGNORED);
    CHECK(tidal_grid_event(grid, home, &out) == TIDAL_GRID_CHANGED);
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);

    tidal_ctx *next = tidal_create(3, 2);
    CHECK(next && tidal_grid_begin(grid, ui, &area, &f, spans, 4));
    CHECK(!tidal_grid_paint(grid, next, f.ticket, (const uint8_t *)"7", 1, offsets, 1, NULL, 1, NULL));
    CHECK(tidal_grid_paint(grid, ui, f.ticket, (const uint8_t *)"7", 1, offsets, 1, NULL, 1, NULL));
    CHECK(tidal_grid_begin(grid, next, &area, &f, spans, 4));
    CHECK(tidal_grid_commit(grid, f.ticket));
    tidal_destroy(ui);
    CHECK(tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_ACTIVATE);
    tidal_destroy(next);
    CHECK(!tidal_grid_cursor_bounds(grid, &cell));
    CHECK(tidal_grid_event(grid, click, &out) == TIDAL_GRID_IGNORED);
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_IGNORED);
    /* A host that draws its own cells can still publish plain geometry. */
    CHECK(tidal_grid_begin(grid, NULL, &area, &f, spans, 4));
    CHECK(tidal_grid_commit(grid, f.ticket));
    CHECK(tidal_grid_event(grid, enter, &out) == TIDAL_GRID_ACTIVATE);
    tidal_grid_destroy(grid);
    return fflush(stdout) == 0 ? 0 : 1;
}
