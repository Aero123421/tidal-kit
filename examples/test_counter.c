/* Compile this file alone. Test the production program without a terminal. */
#define TIDAL_NO_MAIN
#include "counter.c"
#undef NDEBUG
#include <assert.h>

int main(void) {
    Counter c = {0};
    tidal_test_screen s;
    assert(tidal_test_init(&s, &app, &c, 36, 2));
    assert(tidal_test_step(&s, 0) && s.drawn);

    assert(tidal_test_feed(&s, "\r", 1));
    assert(tidal_test_send(&s, tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 1, 0, 0)));
    assert(c.count == 2 && tidal_test_step(&s, 0) && s.drawn);

    uint8_t text[256];
    uint32_t n = tidal_snapshot(s.ctx, text, sizeof text);
    assert(n >= 9 && n <= sizeof text && !memcmp(text, "Count   2", 9));
    assert(!memchr(text, '\033', n));
    assert(tidal_test_resize(&s, 1, 1));
    assert(tidal_test_step(&s, 0) && s.drawn);
    assert(tidal_snapshot(s.ctx, text, sizeof text) == 1 && text[0] == '2');

    c.count = 9;
    assert(tidal_test_feed(&s, "\r", 1) && c.count == 10);
    assert(tidal_test_step(&s, 0) && s.drawn);
    assert(tidal_snapshot(s.ctx, text, sizeof text) == 3 && !memcmp(text, "…", 3));
    assert(tidal_test_resize(&s, 2, 2));
    assert(tidal_test_step(&s, 0) && s.drawn);
    assert(tidal_snapshot(s.ctx, text, sizeof text) == 5 && !memcmp(text, "10\n  ", 5));
    assert(tidal_test_resize(&s, 9, 2));
    assert(tidal_test_step(&s, 0) && s.drawn);
    assert(tidal_snapshot(s.ctx, text, sizeof text) == 19 && !memcmp(text + 10, "Enter Esc", 9));

    /* A standalone Escape remains pending until the decoder times out. */
    assert(tidal_test_feed(&s, "\033", 1) && !s.finished);
    assert(tidal_test_timeout(&s) && s.finished && !s.error);
    tidal_test_deinit(&s);
    return 0;
}
