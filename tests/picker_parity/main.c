#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Picker parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    tidal_ctx *ui = tidal_create(46, 7);
    const tidal_rect area = {3, 1, 55, 8};
    const char labels[] = "east\0東京\0west\0東京\0京橋\0north";
    tidal_picker *p = tidal_picker_create_multi((const uint8_t *)labels, sizeof labels);
    CHECK(ui && p && tidal_picker_set_checked(p, 5, 1));
    const uint32_t steps[][6] = {
        {TIDAL_KEY, TIDAL_KEY_CHAR, 0x4eac, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_F2, 0, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_DOWN, 0, TIDAL_SHIFT, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_DOWN, 0, TIDAL_SHIFT, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_UP, 0, TIDAL_SHIFT, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_CHAR, 0x6a4b, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_F3, 0, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_F2, 0, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_DOWN, 0, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_ESCAPE, 0, 0, 0, 0},
        {TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0},
    };
    for (size_t i = 0; i < sizeof steps / sizeof *steps; ++i) {
        uint32_t words[6], checked[6];
        for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&steps[i][j]);
        if (steps[i][1] == TIDAL_KEY_F3) {
            CHECK(!tidal_picker_reviewing(p));
            CHECK(!tidal_picker_set_review_enabled(p, 2));
            CHECK(tidal_picker_set_review_enabled(p, 1));
        }
        uint32_t expected = steps[i][1] == TIDAL_KEY_ENTER ? TIDAL_PICK_CONFIRMED : TIDAL_PICK_CHANGED;
        CHECK(tidal_picker_event(p, words) == expected);
        if (steps[i][1] == TIDAL_KEY_F3) CHECK(tidal_picker_reviewing(p));
        if (steps[i][1] == TIDAL_KEY_ESCAPE) CHECK(!tidal_picker_reviewing(p));
        CHECK(tidal_picker_draw(p, ui, &area, 1, NULL));
        CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_CHECKED);
        uint32_t count = tidal_picker_checked(p, checked, 6);
        CHECK(count <= 6 && tidal_picker_selected(p));
        CHECK(printf("%u,%u", tidal_picker_count(p), tidal_picker_selected(p) - 1) > 0);
        for (uint32_t j = 0; j < count; ++j) CHECK(printf(",%u", checked[j]) > 0);
        CHECK(putchar(0) != EOF);
        uint8_t bytes[1024];
        uint32_t n = tidal_snapshot(ui, bytes, sizeof bytes);
        CHECK(n <= sizeof bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
        n = tidal_render(ui);
        CHECK(n != TIDAL_RENDER_ERROR);
        if (n) CHECK(fwrite(tidal_output(ui), 1, n, stdout) == n);
        CHECK(putchar(0) != EOF);
    }
    tidal_picker_reset(p);
    const tidal_rect compact = {3, 1, 32, 1};
    const uint32_t filter[] = {TIDAL_KEY, TIDAL_KEY_CHAR, 0x6771, 0, 0, 0};
    const uint32_t down[] = {TIDAL_KEY, TIDAL_KEY_DOWN, 0, 0, 0, 0};
    uint32_t words[6];
    for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&filter[j]);
    CHECK(tidal_picker_event(p, words) == TIDAL_PICK_CHANGED);
    CHECK(tidal_picker_draw(p, ui, &compact, 1, NULL));
    for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&down[j]);
    CHECK(tidal_picker_event(p, words) == TIDAL_PICK_CHANGED);
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_STALE && tidal_picker_selected(p) == 4);
    CHECK(tidal_picker_draw(p, ui, &compact, 1, NULL));
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_CURRENT && !tidal_picker_checked(p, NULL, 0));

    /* Compact or full, a resized surface cannot accept a previous target.
     * Checked indices survive. Moving to another surface transfers the watch. */
    const tidal_event enter = tidal_key_event(TIDAL_KEY_ENTER, 0, 0);
    const tidal_event click = tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 4, 2, 0);
    CHECK(tidal_picker_set_checked(p, 5, 1));
    CHECK(tidal_picker_draw(p, ui, &area, 1, NULL));
    CHECK(tidal_resize(ui, 46, 7) && !tidal_resize(ui, 46, 0));
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_CHECKED);
    CHECK(tidal_resize(ui, 24, 6) && tidal_resize(ui, 46, 7));
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_STALE);
    const tidal_event extend = tidal_key_event(TIDAL_KEY_UP, 0, TIDAL_SHIFT);
    CHECK(tidal_picker_event(p, extend.words) == TIDAL_PICK_IGNORED);
    CHECK(tidal_picker_selected(p) == 4);
    CHECK(tidal_picker_event(p, click.words) == TIDAL_PICK_IGNORED);
    CHECK(tidal_picker_event(p, enter.words) == TIDAL_PICK_IGNORED);
    CHECK(tidal_picker_checked(p, NULL, 0) == 1 && tidal_picker_is_checked(p, 5));
    tidal_ctx *next = tidal_create(46, 7);
    CHECK(next && tidal_picker_draw(p, next, &area, 1, NULL));
    tidal_destroy(ui);
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_CHECKED);
    CHECK(tidal_picker_event(p, enter.words) == TIDAL_PICK_CONFIRMED);
    tidal_destroy(next);
    CHECK(tidal_picker_confirmation(p) == TIDAL_CONFIRM_STALE);
    CHECK(tidal_picker_event(p, enter.words) == TIDAL_PICK_IGNORED);
    tidal_picker_destroy(p);
    return fflush(stdout) == 0 ? 0 : 1;
}
