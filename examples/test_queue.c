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

static void send_event(Queue *q, enum tidal_event_kind kind, uint32_t value) {
    tidal_event e = tidal_event_from_fields(kind, 0, value, 0, 0, 0);
    enum tidal_action action = update(q, TIDAL_EVENT, &e);
    assert(action == TIDAL_IGNORE || action == TIDAL_REDRAW);
}

/* Losing the input area cannot commit a prefix or strand a pending paste. */
enum interruption { END_WHILE_HIDDEN, END_AFTER_RESTORE, LOSE_FOCUS };
static void interrupted_paste(enum interruption when) {
    Queue q = {0};
    assert(queue_init(&q));
    tidal_ctx *ctx = tidal_create(72, 12);
    assert(ctx);
    frame(&q, ctx, 72, "Night bus maps");
    send_key(&q, TIDAL_KEY_CHAR, 'g');
    send_event(&q, TIDAL_PASTE_BEGIN, 0);
    send_event(&q, TIDAL_PASTE_BYTE, 'a');
    if (when == LOSE_FOCUS) {
        /* Focused input drops the remainder, including the delimiter. */
        send_event(&q, TIDAL_FOCUS, 0);
        send_event(&q, TIDAL_FOCUS, 1);
    } else {
        frame(&q, ctx, 20, "Resize");
        send_event(&q, TIDAL_PASTE_BYTE, 'l');
        if (when == END_AFTER_RESTORE) frame(&q, ctx, 72, "Gallery guide");
        send_event(&q, TIDAL_PASTE_BYTE, 'l');
        send_event(&q, TIDAL_PASTE_END, 0);
    }
    frame(&q, ctx, 72, "Gallery guide");
    uint8_t query[8];
    assert(tidal_picker_query(q.picker, query, sizeof query) == 1 && query[0] == 'g');
    send_key(&q, TIDAL_KEY_ENTER, 0);
    assert(!q.modal);
    send_key(&q, TIDAL_KEY_DOWN, 0);
    send_key(&q, TIDAL_KEY_ENTER, 0);
    assert(q.modal && tidal_picker_selected(q.picker) == 2);
    frame(&q, ctx, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == CANCEL);
    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 72, "Gallery guide");
    send_event(&q, TIDAL_PASTE_BEGIN, 0);
    send_event(&q, TIDAL_PASTE_BYTE, 'a');
    frame(&q, ctx, 32, "Gallery guide");
    send_event(&q, TIDAL_PASTE_BYTE, 'l');
    send_event(&q, TIDAL_PASTE_END, 0);
    assert(tidal_picker_query(q.picker, query, sizeof query) == 3 && !memcmp(query, "gal", 3));
    queue_destroy(&q);
    tidal_destroy(ctx);
}

int main(void) {
    interrupted_paste(END_WHILE_HIDDEN);
    interrupted_paste(END_AFTER_RESTORE);
    interrupted_paste(LOSE_FOCUS);
    Queue q = {0};
    assert(queue_init(&q));
    /* Keep the surface alive between frames. Destroying it cancels input. */
    tidal_ctx *ctx = tidal_create(72, 12);
    assert(ctx);
    frame(&q, ctx, 72, "Night bus maps");
    uint32_t cursor[2];
    assert(tidal_text_cursor(ctx, cursor));
    send_event(&q, TIDAL_FOCUS, 0);
    frame(&q, ctx, 72, "Night bus maps");
    assert(!tidal_text_cursor(ctx, cursor));
    tidal_event ignored = tidal_key_event(TIDAL_KEY_CHAR, 'x', 0);
    assert(update(&q, TIDAL_EVENT, &ignored) == TIDAL_IGNORE);
    send_event(&q, TIDAL_FOCUS, 1);
    frame(&q, ctx, 72, "Night bus maps");
    assert(tidal_text_cursor(ctx, cursor));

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
    tidal_rect apply;
    uint32_t active[14], inactive[14], restored[14];
    assert(tidal_focus_bounds(q.focus, APPLY, &apply));
    assert(tidal_cell_at(ctx, apply.x, apply.y, active));
    send_event(&q, TIDAL_FOCUS, 0);
    frame(&q, ctx, 72, "Release job?");
    assert(tidal_cell_at(ctx, apply.x, apply.y, inactive));
    assert(memcmp(active, inactive, sizeof active));
    ignored = tidal_key_event(TIDAL_KEY_ENTER, 0, 0);
    assert(update(&q, TIDAL_EVENT, &ignored) == TIDAL_IGNORE);
    assert(q.modal && !q.released[4]);
    send_event(&q, TIDAL_FOCUS, 1);
    frame(&q, ctx, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == APPLY);
    assert(tidal_cell_at(ctx, apply.x, apply.y, restored));
    assert(!memcmp(active, restored, sizeof active));
    send_key(&q, TIDAL_KEY_ENTER, 0);
    frame(&q, ctx, 72, "Ready for print");
    assert(q.released[4] && !q.released[0]);
    queue_destroy(&q);
    tidal_destroy(ctx);
    return 0;
}
