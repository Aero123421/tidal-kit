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

static void checkpoints(void) {
    const uint8_t draft[] = "\u212a\u0301\r\nk", key[] = "k", lf[] = "\n", invalid[] = {0xff};
    uint8_t long_query[513];
    memset(long_query, 'x', sizeof long_query);
    uint32_t state[5], before[5];
    tidal_textarea *e = tidal_textarea_create(draft, sizeof draft - 1, 64);
    CHECK(e && !tidal_textarea_modified(e));
    const uint64_t initial = tidal_textarea_revision(e);
    CHECK(initial && !tidal_textarea_revision(NULL) && tidal_textarea_modified(NULL) == UINT32_MAX);
    CHECK(!tidal_textarea_mark_saved(NULL, initial) && tidal_textarea_find(NULL, key, 1, 0) == UINT32_MAX);
    CHECK(!tidal_textarea_mark_saved(e, 0) && !tidal_textarea_mark_saved(e, UINT64_MAX));

    /* Start at EOF. A folded k matches the three-byte Kelvin sign and
       selects its combining accent too. Reverse wrap lands on the last k. */
    const uint32_t fold = TIDAL_SEARCH_IGNORE_CASE, back = TIDAL_SEARCH_BACKWARD;
    CHECK(!tidal_textarea_find(e, key, 1, fold | TIDAL_SEARCH_NO_WRAP));
    CHECK(tidal_textarea_find(e, key, 1, fold) == 1);
    CHECK(tidal_textarea_state(e, state) && state[0] == 0 && state[1] == 1 && state[3] == 0 && state[4] == 5);
    CHECK(!tidal_textarea_find(e, key, 1, back | fold | TIDAL_SEARCH_NO_WRAP));
    CHECK(tidal_textarea_find(e, key, 1, back | fold) == 1);
    CHECK(tidal_textarea_state(e, state) && state[0] == 1 && state[1] == 0 && state[3] == 7 && state[4] == 8);
    CHECK(event(e, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0) == TIDAL_EDIT_IGNORED);
    CHECK(tidal_textarea_find(e, lf, 1, back) == 1);
    CHECK(event(e, TIDAL_PASTE_END, 0, 0, 0, 0, 0) == TIDAL_EDIT_REJECTED);
    CHECK(tidal_textarea_state(e, before) && before[0] == 0 && before[1] == 1 && before[3] == 5 && before[4] == 7);

    /* Reflow and failed searches preserve both selection and pending paste. */
    CHECK(event(e, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0) == TIDAL_EDIT_IGNORED);
    CHECK(event(e, TIDAL_PASTE_BYTE, 0, '!', 0, 0, 0) == TIDAL_EDIT_IGNORED);
    CHECK(!tidal_textarea_set_wrap(NULL, TIDAL_WRAP_WORD) && tidal_textarea_wrap(NULL) == UINT32_MAX);
    CHECK(tidal_textarea_height(NULL, 1, 1) == UINT32_MAX && tidal_textarea_height(e, 8193, 1) == UINT32_MAX);
    CHECK(tidal_textarea_set_wrap(e, TIDAL_WRAP_WORD));
    CHECK(!tidal_textarea_set_wrap(e, UINT32_MAX) && tidal_textarea_wrap(e) == TIDAL_WRAP_WORD);
    CHECK(!tidal_textarea_find(e, NULL, 0, 0) && !tidal_textarea_find(e, long_query, 512, 0));
    CHECK(tidal_textarea_find(e, NULL, 1, 0) == UINT32_MAX);
    CHECK(tidal_textarea_find(e, long_query, 513, 0) == UINT32_MAX);
    CHECK(tidal_textarea_find(e, invalid, 1, 0) == UINT32_MAX);
    CHECK(tidal_textarea_find(e, key, 1, 8) == UINT32_MAX);
    CHECK(tidal_textarea_state(e, state) && !memcmp(before, state, sizeof state));
    CHECK(tidal_textarea_revision(e) == initial && !tidal_textarea_modified(e));
    CHECK(event(e, TIDAL_PASTE_END, 0, 0, 0, 0, 0) == TIDAL_EDIT_EDITED);

    /* A save completes after another edit. Only undo returns to clean. */
    const uint64_t saving = tidal_textarea_revision(e);
    CHECK(saving && saving != initial && tidal_textarea_modified(e) == 1);
    CHECK(tidal_textarea_insert(e, key, 1));
    const uint64_t latest = tidal_textarea_revision(e);
    CHECK(latest && latest != saving && latest != initial && tidal_textarea_mark_saved(e, saving) == 1);
    CHECK(tidal_textarea_revision(e) == latest && tidal_textarea_modified(e) == 1);
    CHECK(event(e, TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL, 0, 0) == TIDAL_EDIT_EDITED);
    CHECK(tidal_textarea_revision(e) == saving && !tidal_textarea_modified(e));
    CHECK(event(e, TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL | TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_EDITED);
    CHECK(!tidal_textarea_set(e, invalid, 1));
    CHECK(tidal_textarea_revision(e) == latest && tidal_textarea_modified(e) == 1);
    CHECK(tidal_textarea_mark_saved(e, latest) == 1 && !tidal_textarea_modified(e));
    CHECK(tidal_textarea_set(e, draft, sizeof draft - 1));
    CHECK(!tidal_textarea_mark_saved(e, initial) && !tidal_textarea_mark_saved(e, latest));
    CHECK(tidal_textarea_revision(e) && !tidal_textarea_modified(e));
    tidal_textarea_destroy(e);
}

static void record(const uint8_t *bytes, uint32_t n) {
    CHECK(bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
}

static void submission(tidal_textarea *editor) {
    uint8_t bytes[64];
    const uint32_t n = tidal_textarea_submission(editor, bytes, sizeof bytes);
    if (n == UINT32_MAX) {
        CHECK(tidal_textarea_submission_state(editor) == TIDAL_SUBMIT_REJECTED);
        record((const uint8_t *)"blocked", 7);
    } else {
        CHECK(n <= sizeof bytes && tidal_textarea_submission_state(editor) == TIDAL_SUBMIT_READY);
        CHECK(fputs("ready:", stdout) >= 0);
        record(bytes, n);
    }
}

static void frame(tidal_textarea *editor, tidal_ctx *ui, const tidal_rect *area) {
    uint32_t state[5], caret[2];
    uint8_t bytes[256];
    submission(editor);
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
    checkpoints();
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

    const uint8_t newer[] = "ks\n海Kſ\nkS", term[] = "ks", a[] = "A", b[] = "B";
    CHECK(tidal_textarea_set(editor, newer, sizeof newer - 1));
    for (unsigned i = 0; i < 2; ++i)
        CHECK(tidal_textarea_find(editor, term, 2, TIDAL_SEARCH_BACKWARD | TIDAL_SEARCH_IGNORE_CASE) == 1);
    CHECK(tidal_textarea_modified(editor) == 0);
    frame(editor, ui, &small);
    CHECK(tidal_textarea_insert(editor, a, 1));
    const uint64_t writing = tidal_textarea_revision(editor);
    CHECK(tidal_textarea_insert(editor, b, 1));
    CHECK(tidal_textarea_mark_saved(editor, writing) == 1 && tidal_textarea_modified(editor) == 1);
    frame(editor, ui, &small);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL, 0, 0) == TIDAL_EDIT_EDITED);
    CHECK(tidal_textarea_modified(editor) == 0 && tidal_textarea_revision(editor) == writing);
    frame(editor, ui, &small);

    const tidal_rect wrapped = {2, 1, 6, 3};
    const uint8_t lines[] = "abc defg\r\n海\tZ";
    CHECK(tidal_textarea_wrap(editor) == TIDAL_WRAP_NONE);
    CHECK(tidal_textarea_set_wrap(editor, TIDAL_WRAP_WORD));
    CHECK(tidal_textarea_set(editor, lines, sizeof lines - 1));
    const uint64_t saved = tidal_textarea_revision(editor);
    CHECK(tidal_textarea_select(editor, 13, 5));
    CHECK(tidal_textarea_wrap(editor) == TIDAL_WRAP_WORD && tidal_textarea_height(editor, 6, UINT32_MAX) == 3);
    CHECK(!tidal_textarea_height(editor, 0, UINT32_MAX) && !tidal_textarea_height(editor, 6, 0));
    CHECK(tidal_textarea_height(editor, 6, 2) == 2);
    frame(editor, ui, &wrapped);
    CHECK(tidal_textarea_height(editor, 12, UINT32_MAX) == 2);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_UP, 0, TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    frame(editor, ui, &wrapped);
    CHECK(tidal_textarea_set_wrap(editor, TIDAL_WRAP_GLYPH));
    frame(editor, ui, &wrapped);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_DOWN, 0, TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    frame(editor, ui, &wrapped);
    frame(editor, ui, &area);
    CHECK(tidal_textarea_set_wrap(editor, TIDAL_WRAP_NONE) && tidal_textarea_height(editor, 6, UINT32_MAX) == 2);
    CHECK(tidal_textarea_revision(editor) == saved && !tidal_textarea_modified(editor));

    const char text[] = "a\r\n\U0001faeaक्षि";
    CHECK(tidal_textarea_set(editor, (const uint8_t *)text, sizeof text - 1));
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_LEFT, 0, TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    frame(editor, ui, &area);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_DELETE, 0, 0, 0, 0) == TIDAL_EDIT_EDITED);
    frame(editor, ui, &area);

    const tidal_rect prose = {2, 1, 4, 3};
    const uint8_t kana[] = "海か\u3099。明日";
    CHECK(tidal_textarea_set_wrap(editor, TIDAL_WRAP_PROSE));
    CHECK(tidal_textarea_set(editor, kana, sizeof kana - 1));
    CHECK(tidal_textarea_wrap(editor) == TIDAL_WRAP_PROSE && tidal_textarea_height(editor, 4, UINT32_MAX) == 4);
    CHECK(tidal_textarea_select(editor, 9, 9));
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_LEFT, 0, TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    frame(editor, ui, &prose);
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_DELETE, 0, 0, 0, 0) == TIDAL_EDIT_EDITED);
    frame(editor, ui, &prose);

    const uint64_t revision = tidal_textarea_revision(editor);
    CHECK(tidal_textarea_paste(editor, bad, sizeof bad - 1, 1) == TIDAL_EDIT_REJECTED);
    submission(editor);
    CHECK(tidal_textarea_move_to(editor, 0, 0, 0));
    submission(editor);
    CHECK(tidal_textarea_paste(editor, NULL, 0, 0) == TIDAL_EDIT_IGNORED);
    submission(editor);
    CHECK(tidal_textarea_acknowledge_rejection(editor) == 1 && !tidal_textarea_acknowledge_rejection(editor));
    CHECK(tidal_textarea_revision(editor) == revision && tidal_textarea_modified(editor) == 1);
    submission(editor);
    CHECK(tidal_textarea_set(editor, NULL, 0));
    submission(editor);

    uint32_t ends[4], start = 0;
    CHECK(tidal_grapheme_ends(text, sizeof text - 1, ends, 4) == 4);
    for (unsigned i = 0; i < 4; ++i) {
        CHECK(start < ends[i] && ends[i] < sizeof text);
        record((const uint8_t *)text + start, ends[i] - start);
        start = ends[i];
    }
    const uint8_t title[] = "OK\n下書";
    CHECK(tidal_textarea_set(editor, title, sizeof title - 1));
    CHECK(event(editor, TIDAL_KEY, TIDAL_KEY_LEFT, 0, TIDAL_SHIFT, 0, 0) == TIDAL_EDIT_MOVED);
    const tidal_part_patch ink = {TIDAL_PART_FIELD, TIDAL_KEEP_COLOR, 0x335577, 128, TIDAL_UNDERLINE, 0};
    const tidal_system sys = {TIDAL_REGULAR, 0, {0,0,0,0,0,0}, 0, 0, &ink, 1};
    for (unsigned i = 0; i < 3; ++i) {
        uint32_t flags = TIDAL_STATE_FOCUSED;
        if (i == 1) flags |= TIDAL_STATE_DISABLED;
        CHECK(tidal_textarea_draw_styled(editor, ui, &area, &sys, flags));
        const uint32_t n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR);
        record(tidal_output(ui), n);
        CHECK(tidal_render(ui) == 0);
    }
    tidal_textarea_destroy(editor);
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
