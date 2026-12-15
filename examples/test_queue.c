/* Test the production program without a terminal, sleeps or a printer. */
#define TIDAL_NO_MAIN
#include "queue.c"
#undef NDEBUG
#include <assert.h>

static void frame(tidal_test_screen *s, uint32_t width, const char *expected) {
    assert(tidal_test_resize(s, width, 12));
    assert(tidal_test_step(s, 0));
    uint8_t text[4096];
    uint32_t n = tidal_snapshot(s->ctx, text, sizeof text - 1);
    assert(n < sizeof text);
    text[n] = 0;
    assert(strstr((const char *)text, expected));
}

static void send_key(tidal_test_screen *s, enum tidal_key_code key, uint32_t cp) {
    assert(tidal_test_send(s, tidal_key_event(key, cp, 0)));
}

static void send_event(tidal_test_screen *s, enum tidal_event_kind kind, uint32_t value) {
    assert(tidal_test_send(s, tidal_event_from_fields(kind, 0, value, 0, 0, 0)));
}

/* Losing the input area cannot commit a prefix or strand a pending paste. */
enum interruption { END_WHILE_HIDDEN, END_AFTER_RESTORE, LOSE_FOCUS };
static void interrupted_paste(enum interruption when) {
    Queue q = {0};
    assert(queue_init(&q));
    tidal_test_screen s;
    assert(tidal_test_init(&s, &app, &q, 72, 12));
    frame(&s, 72, "Night bus maps");
    send_key(&s, TIDAL_KEY_CHAR, 'g');
    send_event(&s, TIDAL_PASTE_BEGIN, 0);
    send_event(&s, TIDAL_PASTE_BYTE, 'a');
    if (when == LOSE_FOCUS) {
        /* Focused input drops the remainder, including the delimiter. */
        send_event(&s, TIDAL_FOCUS, 0);
        send_event(&s, TIDAL_FOCUS, 1);
    } else {
        frame(&s, 20, "Resize");
        send_event(&s, TIDAL_PASTE_BYTE, 'l');
        if (when == END_AFTER_RESTORE) frame(&s, 72, "Gallery guide");
        send_event(&s, TIDAL_PASTE_BYTE, 'l');
        send_event(&s, TIDAL_PASTE_END, 0);
    }
    frame(&s, 72, "Gallery guide");
    uint8_t query[8];
    assert(tidal_picker_query(q.picker, query, sizeof query) == 1 && query[0] == 'g');
    send_key(&s, TIDAL_KEY_ENTER, 0);
    assert(!q.modal);
    send_key(&s, TIDAL_KEY_DOWN, 0);
    send_key(&s, TIDAL_KEY_ENTER, 0);
    assert(q.modal && tidal_picker_selected(q.picker) == 2);
    frame(&s, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == CANCEL);
    send_key(&s, TIDAL_KEY_ENTER, 0);
    frame(&s, 72, "Gallery guide");
    send_event(&s, TIDAL_PASTE_BEGIN, 0);
    send_event(&s, TIDAL_PASTE_BYTE, 'a');
    frame(&s, 32, "Gallery guide");
    send_event(&s, TIDAL_PASTE_BYTE, 'l');
    send_event(&s, TIDAL_PASTE_END, 0);
    assert(tidal_picker_query(q.picker, query, sizeof query) == 3 && !memcmp(query, "gal", 3));
    queue_destroy(&q);
    tidal_test_deinit(&s);
}

int main(void) {
    interrupted_paste(END_WHILE_HIDDEN);
    interrupted_paste(END_AFTER_RESTORE);
    interrupted_paste(LOSE_FOCUS);
    Queue q = {0};
    assert(queue_init(&q));
    /* Keep the surface alive between frames. Destroying it cancels input. */
    tidal_test_screen s;
    assert(tidal_test_init(&s, &app, &q, 72, 12));
    frame(&s, 72, "Night bus maps");
    uint32_t cursor[2];
    assert(tidal_text_cursor(s.ctx, cursor));
    send_event(&s, TIDAL_FOCUS, 0);
    frame(&s, 72, "Night bus maps");
    assert(!tidal_text_cursor(s.ctx, cursor));
    assert(tidal_test_feed(&s, "x", 1));
    assert(!tidal_picker_query(q.picker, NULL, 0));
    /* The callback also guards against input sent outside the runner. */
    tidal_event ignored = tidal_key_event(TIDAL_KEY_CHAR, 'x', 0);
    assert(update(&q, TIDAL_EVENT, &ignored) == TIDAL_IGNORE);
    send_event(&s, TIDAL_FOCUS, 1);
    frame(&s, 72, "Night bus maps");
    assert(tidal_text_cursor(s.ctx, cursor));

    /* A filter changes the visible row, not the job's original index. */
    send_key(&s, TIDAL_KEY_CHAR, 0x6771); /* 東 */
    frame(&s, 32, "Tokyo");
    assert(tidal_picker_selected(q.picker) == 5);
    send_key(&s, TIDAL_KEY_ENTER, 0);
    frame(&s, 32, "Release job?");
    assert(tidal_focus_current(q.focus) == CANCEL);
    send_key(&s, TIDAL_KEY_ENTER, 0);
    frame(&s, 32, "On hold");
    assert(!q.released[4]);

    send_key(&s, TIDAL_KEY_ENTER, 0);
    frame(&s, 72, "Release job?");
    send_key(&s, TIDAL_KEY_TAB, 0);
    frame(&s, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == APPLY);
    tidal_rect apply;
    uint32_t active[14], inactive[14], restored[14];
    assert(tidal_focus_bounds(q.focus, APPLY, &apply));
    assert(tidal_cell_at(s.ctx, apply.x, apply.y, active));
    send_event(&s, TIDAL_FOCUS, 0);
    frame(&s, 72, "Release job?");
    assert(tidal_cell_at(s.ctx, apply.x, apply.y, inactive));
    assert(memcmp(active, inactive, sizeof active));
    assert(tidal_test_feed(&s, "\r", 1));
    assert(q.modal && !q.released[4]);
    ignored = tidal_key_event(TIDAL_KEY_ENTER, 0, 0);
    assert(update(&q, TIDAL_EVENT, &ignored) == TIDAL_IGNORE);
    assert(q.modal && !q.released[4]);
    send_event(&s, TIDAL_FOCUS, 1);
    frame(&s, 72, "Release job?");
    assert(tidal_focus_current(q.focus) == APPLY);
    assert(tidal_cell_at(s.ctx, apply.x, apply.y, restored));
    assert(!memcmp(active, restored, sizeof active));
    send_key(&s, TIDAL_KEY_ENTER, 0);
    frame(&s, 72, "Ready for print");
    assert(q.released[4] && !q.released[0]);
    assert(tidal_test_feed(&s, "\003", 1) && s.finished && !s.error);
    queue_destroy(&q);
    tidal_test_deinit(&s);
    return 0;
}
