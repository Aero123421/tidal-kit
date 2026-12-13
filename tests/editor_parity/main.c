#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Editor parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

static uint32_t event(tidal_textarea *editor, uint32_t kind, uint32_t code,
                      uint32_t cp, uint32_t mods, uint32_t x, uint32_t y) {
    uint32_t words[] = {kind, code, cp, mods, x, y};
    /* Host to little-endian uses the same byte swap as the reverse. */
    for (int i = 0; i < 6; ++i) words[i] = tidal_read_word(&words[i]);
    return tidal_textarea_event(editor, words);
}

static void record(const uint8_t *bytes, uint32_t n) {
    CHECK(bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
}

static void frame(tidal_textarea *editor, tidal_ctx *ui, const tidal_rect *area) {
    uint32_t state[5], caret[2];
    uint8_t bytes[256];
    CHECK(tidal_textarea_draw(editor, ui, area, 1, NULL));
    CHECK(tidal_textarea_state(editor, state));
    CHECK(tidal_text_cursor(ui, caret));
    CHECK(printf("%u,%u,%u,%u,%u,%u,%u", state[0], state[1], state[2], state[3],
                 state[4], tidal_read_word(caret), tidal_read_word(caret + 1)) > 0);
    CHECK(putchar(0) != EOF);
    uint32_t n = tidal_textarea_text(editor, bytes, sizeof bytes);
    CHECK(n <= sizeof bytes);
    record(bytes, n);
    n = tidal_snapshot(ui, bytes, sizeof bytes);
    CHECK(n <= sizeof bytes);
    record(bytes, n);
    n = tidal_render(ui);
    CHECK(n && n != TIDAL_RENDER_ERROR);
    record(tidal_output(ui), n);
    CHECK(tidal_render(ui) == 0);
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    const uint8_t initial[] = "a海\r\n東京\u3000大阪";
    const uint8_t bad[] = "bad", paste[] = "🚢\re\u0301\t42\r\nFin";
    const uint8_t next[] = "abc\nabcdefghij", insert[] = "Y";
    const tidal_rect area = {2, 1, 12, 3}, small = {2, 1, 5, 2};
    tidal_ctx *ui = tidal_create(16, 5);
    tidal_textarea *editor = tidal_textarea_create(initial, sizeof initial - 1, 64);
    CHECK(ui && editor);

    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_LEFT, 0, TIDAL_CTRL | TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    CHECK(tidal_textarea_paste(editor, bad, sizeof bad - 1, 1) == TIDAL_EDIT_REJECTED);
    frame(editor, ui, &area);
    CHECK(tidal_textarea_paste(editor, paste, sizeof paste - 1, 0) == TIDAL_EDIT_EDITED);
    frame(editor, ui, &area);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL, 0, 0) == TIDAL_EDIT_EDITED);
    frame(editor, ui, &area);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL | TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_EDITED);
    frame(editor, ui, &area);

    CHECK(tidal_textarea_set(editor, next, sizeof next - 1));
    CHECK(tidal_textarea_draw(editor, ui, &small, 1, NULL));
    CHECK(event(editor, TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 2, 1) == TIDAL_EDIT_MOVED);
    CHECK(tidal_textarea_draw(editor, ui, &small, 1, NULL));
    CHECK(event(editor, TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_RELEASE, 0, 2, 1) == TIDAL_EDIT_MOVED);
    CHECK(tidal_textarea_insert(editor, insert, sizeof insert - 1));
    frame(editor, ui, &small);

    const uint8_t draft[] = "a海\r\ne\xcc\x81\t東京", query[] = "E";
    uint32_t span[2];
    uint8_t selected[3];
    CHECK(tidal_textarea_set(editor, draft, sizeof draft - 1));
    CHECK(tidal_find(draft, sizeof draft - 1, query, sizeof query - 1, span) == 1);
    CHECK(tidal_textarea_select(editor, span[1], span[0]));
    CHECK(tidal_textarea_selected(editor, selected, sizeof selected) == sizeof selected);
    CHECK(!memcmp(selected, "e\xcc\x81", sizeof selected));
    frame(editor, ui, &small);
    CHECK(tidal_textarea_move_to(editor, 0, 2, 1));
    frame(editor, ui, &small);
    tidal_textarea_destroy(editor);
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
