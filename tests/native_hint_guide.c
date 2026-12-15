/* Exercise the public shortcut guide with the same items a hint bar uses. */
#include <tidal.h>
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t cell(tidal_ctx *ctx, uint32_t x, uint32_t y, unsigned field) {
    uint32_t words[14];
    assert(tidal_cell_at(ctx, x, y, words));
    const unsigned char *p = (const unsigned char *)&words[field];
    return p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void position(tidal_guide_position p, uint32_t item, uint32_t line) {
    assert(p.item == item && p.line == line);
}

static void tiny(tidal_ctx *ctx) {
    tidal_hint_guide_layout page;
    tidal_rect area = {0, 0, 1, 1};
    const tidal_hint item = {"K", 1, "X", 1, NULL, 0, 0};
    tidal_fill(ctx, 0, 0, 2, 1, '#', 0, 0, 0);
    assert(tidal_hint_guide(ctx, &area, NULL, NULL, 0, NULL, &page));
    assert(!page.count && !page.end && !page.rows && !page.total_rows);
    position(page.first, 0, 0);
    assert(cell(ctx, 0, 0, 0) == ' ' && cell(ctx, 1, 0, 0) == '#');

    assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, NULL, &page));
    assert(page.count == 1 && page.end == 1 && !page.label_x);
    assert(page.rows == 1 && page.total_rows == 2 && cell(ctx, 0, 0, 0) == 'K');
    position(page.next, 0, 1);
    position(page.last, 0, 1);
    tidal_hint_guide_options options = {.first = {UINT32_MAX, UINT32_MAX}};
    assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, &options, &page));
    position(page.first, 0, 1);
    assert(cell(ctx, 0, 0, 0) == 'X');

    area.h = 0;
    assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, &options, &page));
    assert(page.count == 1 && !page.end && !page.rows && page.total_rows == 2);
    position(page.first, 0, 0);
    position(page.next, 0, 0);
    area = (tidal_rect){0, 0, 0, 1};
    assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, &options, &page));
    assert(page.count == 1 && !page.end && !page.rows && !page.total_rows);
    assert(cell(ctx, 0, 0, 0) == 'X');
}

static void captions(tidal_ctx *ctx) {
    const char text[] = "設定を変更する";
    const tidal_hint items[] = {
        {"F1", 2, text, sizeof text - 1, "?", 1, 0},
        {"q", 1, "Quit", 4, NULL, 0, 100},
    };
    const tidal_rect viewport = {0, 0, 16, 3};
    const tidal_rect clipped = {8, 5, UINT32_MAX, UINT32_MAX};
    tidal_hint_guide_layout measured, page;
    tidal_fill(ctx, 0, 0, 24, 8, '#', 0, 0, 0);
    assert(tidal_hint_guide(NULL, &viewport, NULL, items, 2, NULL, &measured));
    assert(tidal_hint_guide(ctx, &clipped, NULL, items, 2, NULL, &page));
    assert(!memcmp(&page, &measured, sizeof page));
    assert(page.end == 2 && page.label_x == 4 && page.rows == 3 && page.total_rows == 3);
    assert(cell(ctx, 7, 5, 0) == '#' && cell(ctx, 8, 4, 0) == '#');
    assert(cell(ctx, 8, 5, 0) == 'F' && cell(ctx, 12, 5, 0) == 0x8a2d); /* 設 */
    assert(cell(ctx, 12, 5, 10) == 2 && !cell(ctx, 13, 5, 10));
    assert(cell(ctx, 12, 6, 0) == 0x308b); /* る */
    assert(cell(ctx, 12, 7, 0) == 'Q' && cell(ctx, 23, 7, 0) == ' ');

    const tidal_rect stacked = {0, 0, 14, 2};
    assert(tidal_hint_guide(ctx, &stacked, NULL, items, 2, NULL, &page));
    assert(!page.label_x && page.rows == 2 && page.end == 1);
    assert(cell(ctx, 0, 0, 0) == 'F' && cell(ctx, 0, 1, 0) == 0x8a2d);
}

static void tall(tidal_ctx *ctx) {
    /* Four caption cells per row. Page through a single action, then resize. */
    const tidal_hint item = {"?", 1, "aaaabbbbccccddddeeeeffff", 24, NULL, 0, 0};
    tidal_rect area = {0, 0, 6, 2};
    tidal_hint_guide_options options = {.gap = 1, .min_label = 4};
    tidal_hint_guide_layout page;
    for (unsigned line = 0; line < 6; line += 2) {
        assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, &options, &page));
        position(page.first, 0, line);
        assert(page.label_x == 2 && page.rows == 2 && page.total_rows == 6);
        assert(cell(ctx, 2, 0, 0) == 'a' + line && cell(ctx, 2, 1, 0) == 'b' + line);
        options.first = page.page_down;
    }
    position(page.last, 0, 4);
    position(page.page_down, 0, 4);
    position(page.page_up, 0, 2);
    position(page.previous, 0, 3);
    area.h = 6;
    assert(tidal_hint_guide(ctx, &area, NULL, &item, 1, &options, &page));
    position(page.first, 0, 0);
    assert(page.rows == 6 && cell(ctx, 2, 5, 0) == 'f');

    /* End must preserve line offsets larger than one byte. */
    char text[4 * 300];
    memset(text, 'x', sizeof text);
    text[sizeof text - 1] = '!';
    const tidal_hint long_item = {"?", 1, text, sizeof text, NULL, 0, 0};
    assert(tidal_hint_guide(NULL, &area, NULL, &long_item, 1, &options, &page));
    position(page.last, 0, 294);
    options.first = page.last;
    assert(tidal_hint_guide(ctx, &area, NULL, &long_item, 1, &options, &page));
    position(page.first, 0, 294);
    assert(page.total_rows == 300 && cell(ctx, 5, 5, 0) == '!');
}

static void many(tidal_ctx *ctx) {
    tidal_hint items[64];
    for (unsigned i = 0; i < 64; ++i) items[i] = (tidal_hint){"k", 1, "Run", 3, NULL, 0, 0};
    const tidal_rect area = {0, 0, 16, 4};
    tidal_hint_guide_options options = {.disabled_hi = UINT32_C(1) << 31};
    tidal_hint_guide_layout page;
    const tidal_part_patch patch = {TIDAL_PART_TITLE, 0x112233, TIDAL_KEEP_COLOR, 255, 0, 0};
    const tidal_system system = {.styles = &patch, .count = 1};
    for (unsigned i = 0; i < 64; i += 4) {
        assert(tidal_hint_guide(ctx, &area, &system, items, 64, &options, &page));
        assert(page.count == 64 && page.total_rows == 64 && page.end == i + 4);
        position(page.first, i, 0);
        position(page.page_up, i ? i - 4 : 0, 0);
        options.first = page.page_down;
    }
    position(page.next, 60, 0);
    position(page.page_down, 60, 0);
    position(page.last, 60, 0);
    assert(cell(ctx, 0, 2, 11) == 0x112233);
    tidal_style disabled, caption;
    assert(tidal_system_style(&system, TIDAL_PART_TITLE, TIDAL_STATE_DISABLED, &disabled));
    assert(tidal_system_style(&system, TIDAL_PART_BODY, 0, &caption));
    assert(cell(ctx, 0, 3, 11) == disabled.fg && cell(ctx, 0, 3, 13) == disabled.attrs);
    assert(cell(ctx, 0, 2, 13) != disabled.attrs);
    assert(cell(ctx, 3, 3, 11) == caption.fg && cell(ctx, 3, 3, 13) == caption.attrs);
}

static void invalid(tidal_ctx *ctx) {
    const tidal_rect area = {0, 0, 24, 8}, oversized = {0, 0, 8193, 1};
    const tidal_system bad_system = {.density = UINT32_MAX};
    const tidal_hint_guide_options bad_options[] = {
        {.gap = 8193}, {.min_label = 8193}, {.disabled_lo = 2}, {.disabled_hi = 1},
    };
    tidal_hint items[65] = {{"K", 1, "Run", 3, NULL, 0, 0}};
    tidal_hint_guide_layout page;
    unsigned char before[sizeof page];
    memset(&page, 0xa5, sizeof page);
    memcpy(before, &page, sizeof page);
    tidal_fill(ctx, 0, 0, 24, 8, '#', 0, 0, 0);
    assert(!tidal_hint_guide(ctx, NULL, NULL, items, 1, NULL, &page));
    assert(!tidal_hint_guide(ctx, &area, NULL, items, 1, NULL, NULL));
    assert(!tidal_hint_guide(ctx, &area, NULL, NULL, 1, NULL, &page));
    assert(!tidal_hint_guide(ctx, &area, NULL, items, 65, NULL, &page));
    assert(!tidal_hint_guide(NULL, &oversized, NULL, items, 1, NULL, &page));
    assert(!tidal_hint_guide(ctx, &area, &bad_system, items, 1, NULL, &page));
    for (unsigned i = 0; i < sizeof bad_options / sizeof *bad_options; ++i)
        assert(!tidal_hint_guide(ctx, &area, NULL, items, 1, &bad_options[i], &page));

    /* Even unused compact text on a later page must validate before paint. */
    items[63] = (tidal_hint){"?", 1, NULL, 0, "\xff", 1, 0};
    assert(!tidal_hint_guide(ctx, &area, NULL, items, 64, NULL, &page));
    static char compact[1024 * 1024];
    memset(compact, 'x', sizeof compact);
    items[0].compact = compact;
    items[0].compact_len = sizeof compact - 3; /* key + caption add four bytes */
    assert(!tidal_hint_guide(ctx, &area, NULL, items, 1, NULL, &page));
    assert(!memcmp(before, &page, sizeof page));
    for (unsigned y = 0; y < 8; ++y)
        for (unsigned x = 0; x < 24; ++x) assert(cell(ctx, x, y, 0) == '#');
    --items[0].compact_len;
    assert(tidal_hint_guide(NULL, &area, NULL, items, 1, NULL, &page));
}

int main(void) {
    tidal_ctx *ctx = tidal_create(24, 8);
    assert(ctx);
    tiny(ctx);
    captions(ctx);
    tall(ctx);
    many(ctx);
    invalid(ctx);
    tidal_destroy(ctx);
    puts("PASS native hint guide");
    return 0;
}
