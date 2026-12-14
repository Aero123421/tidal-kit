/* Compile this file alone to test the same callbacks as the interactive app. */
#define TIDAL_NO_MAIN
#include "counter.c"
#undef NDEBUG
#include <assert.h>

int main(void) {
    Counter c = {0};
    tidal_event enter = tidal_key_event(TIDAL_KEY_ENTER, 0, 0);
    tidal_event click = tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 1, 0, 0);
    tidal_event esc = tidal_key_event(TIDAL_KEY_ESCAPE, 0, 0);
    assert(update(&c, TIDAL_EVENT, &enter) == TIDAL_REDRAW);
    assert(update(&c, TIDAL_EVENT, &click) == TIDAL_REDRAW);
    assert(c.count == 2);

    tidal_rect area = {0, 0, 36, 2};
    tidal_ctx *ctx = tidal_create(area.w, area.h);
    assert(ctx && draw(&c, ctx, area));
    uint8_t text[256];
    uint32_t n = tidal_snapshot(ctx, text, sizeof text);
    assert(n >= 9 && n <= sizeof text && !memcmp(text, "Count   2", 9));
    assert(!memchr(text, '\033', n));
    tidal_destroy(ctx);

    assert(update(&c, TIDAL_EVENT, &esc) == TIDAL_QUIT);
    return 0;
}
