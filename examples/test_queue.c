/* The test drives the app directly. No terminal, sleep or simulated printer. */
#define TIDAL_NO_MAIN
#include "queue.c"
#undef NDEBUG
#include <assert.h>

static void frame(Queue *q, tidal_ctx *ctx, uint32_t width, const char *expected) {
    tidal_rect screen = {0, 0, width, 12};
    assert(tidal_resize(ctx, width, screen.h));
    assert(draw(q, ctx, screen));
    uint8_t text[4096];
    uint32_t n = tidal_snapshot(ctx, text, sizeof text - 1);
    assert(n < sizeof text);
    text[n] = 0;
    assert(strstr((const char *)text, expected));
}

static void send_key(Queue *q, enum tidal_key_code key, uint32_t cp) {
    tidal_event e = tidal_key_event(key, cp, 0);
    assert(update(q, TIDAL_EVENT, &e) == TIDAL_REDRAW);
}

int main(void) {
    Queue q = {0};
    assert(queue_init(&q));
    /* Keep the surface alive between frames. Destroying it cancels input. */
    tidal_ctx *ctx = tidal_create(72, 12);
    assert(ctx);
    frame(&q, ctx, 72, "Night bus maps");

    /* A filter changes the visible row, not the job's original index. */
    send_key(&q, TIDAL_KEY_CHAR, 0x6771); /* 東 */
    frame(&q, ctx, 32, "Tokyo");
    assert(tidal_picker_selected(q.picker) == 5);
    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 32, "Release job?");
    assert(tidal_focus_current(q.focus) == CANCEL);
    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 32, "On hold");
    assert(!q.released[4]);

    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 72, "Release job?");
    send_key(&q, TIDAL_KEY_TAB, 0);
    frame(&q, ctx, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == APPLY);
    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 72, "Ready for print");
    assert(q.released[4] && !q.released[0]);
    queue_destroy(&q);
    tidal_destroy(ctx);
    return 0;
}
