/* Drive the same C11/C++11 callbacks as tidal_run, without opening a terminal. */
#include <tidal_app.h>
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    tidal_test_screen screen;
    tidal_program program;
    tidal_focus *router;
    tidal_frame frame;
    tidal_event last;
    unsigned draws, ticks, wakes, idles, events, focus, clicks, enters, ctrl;
    unsigned begins, ends, pasted, confirmed;
    uint32_t target, request;
    int animate, fail_draw, fail_update, reenter;
} Probe;

static void check_reentry(Probe *p) {
    if (!p->reenter) return;
    p->reenter = 0;
    assert(!tidal_test_step(&p->screen, 400));
    assert(!tidal_test_resize(&p->screen, 8, 2));
    assert(!tidal_test_feed(&p->screen, "x", 1));
    assert(!tidal_test_signal(&p->screen, TIDAL_WAKE));
    assert(!p->screen.finished && !p->screen.error);
}

static int draw(void *model, tidal_ctx *ctx, tidal_rect area) {
    Probe *p = (Probe *)model;
    assert(ctx == p->screen.ctx && area.w == p->screen.screen.w && area.h == p->screen.screen.h);
    assert(tidal_frame_info(ctx, &p->frame));
    ++p->draws;
    check_reentry(p);
    if (p->fail_draw) return 0;
    if (p->animate) {
        /* Request the slower rate last. The faster rate must win. */
        p->request = tidal_request_frame(ctx, 50);
        assert(tidal_request_frame(ctx, 10) == p->request);
    }
    tidal_clear(ctx, 0);
    if (p->router) {
        tidal_focus_region fields[] = {
            {area.w >= 60 ? 1u : 2u, {0, 0, area.w, 1}, TIDAL_FOCUS_CAPTURE},
            {3, {0, 1, area.w, 1}, TIDAL_FOCUS_CAPTURE}
        };
        assert(tidal_focus_sync(p->router, ctx, fields, 2, 0));
    }
    return tidal_text(ctx, 0, 0, area.w, "READY", 5, 0xffffff, 0, 0) != 0;
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    Probe *p = (Probe *)model;
    assert((step == TIDAL_EVENT) == (e != NULL));
    check_reentry(p);
    if (step == TIDAL_TICK) { ++p->ticks; return TIDAL_REDRAW; }
    if (step == TIDAL_WAKE) { ++p->wakes; return TIDAL_REDRAW; }
    if (step == TIDAL_IDLE) { ++p->idles; return TIDAL_IGNORE; }
    assert(e);
    p->last = *e;
    ++p->events;
    if (p->fail_update) return TIDAL_FAIL;
    if (e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_CHAR && e->key.cp == 'q')
        return TIDAL_QUIT;
    if (e->kind == TIDAL_FOCUS) ++p->focus;
    if (e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_ENTER) ++p->enters;
    if (e->kind == TIDAL_KEY && (e->mods & TIDAL_CTRL)) ++p->ctrl;
    if (e->kind == TIDAL_MOUSE && e->mouse.kind == TIDAL_MOUSE_PRESS &&
        e->mouse.x == 1 && e->mouse.y == 0) ++p->clicks;
    if (e->kind == TIDAL_PASTE_BEGIN) ++p->begins;
    if (e->kind == TIDAL_PASTE_BYTE) ++p->pasted;
    if (e->kind == TIDAL_PASTE_END) ++p->ends;
    if (p->router) {
        tidal_focus_result r;
        assert(tidal_focus_event(p->router, e->words, &r));
        p->target = r.target;
        if (tidal_focus_confirmed(p->router)) ++p->confirmed;
    }
    return TIDAL_REDRAW;
}

static void start(Probe *p, uint32_t flags, uint32_t tick_ms) {
    memset(p, 0, sizeof *p);
    p->program.draw = draw;
    p->program.update = update;
    p->program.mouse = 1;
    p->program.flags = flags;
    p->program.tick_ms = tick_ms;
    assert(tidal_test_init(&p->screen, &p->program, p, 80, 24));
    assert(!p->draws && !p->ticks && !p->screen.finished);
}

static void feed(tidal_test_screen *s, const char *read) {
    assert(tidal_test_feed(s, read, strlen(read)));
}

static void terminal_input(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    start(&p, TIDAL_FOCUSED_INPUT, 0);
    assert(tidal_test_step(s, 0) && s->drawn && s->bytes && tidal_output(s->ctx));
    /* Same packet as the live runner. Blur hides Enter, Ctrl+C ends dispatch. */
    feed(s, "\033[O\r\033[I\033[<0;2;1M\033[<0;2;1m\003x");
    assert(p.focus == 2 && !p.enters && p.clicks == 1 && !p.ctrl && p.events == 4);
    assert(s->finished && !s->error && p.draws == 1);
    assert(!tidal_test_step(s, 0) && !tidal_test_feed(s, "x", 1));
    assert(!tidal_test_resize(s, 20, 4) && !tidal_test_timeout(s));
    assert(!tidal_test_send(s, tidal_key_event(TIDAL_KEY_ENTER, 0, 0)));
    assert(!tidal_test_signal(s, TIDAL_WAKE) && p.events == 4 && !p.wakes);
    tidal_test_deinit(s);

    start(&p, TIDAL_FOCUSED_INPUT | TIDAL_HANDLE_CTRL_C, 0);
    assert(tidal_test_step(s, 0));
    assert(tidal_test_send(s, tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 1, 0, 0)));
    feed(s, "\033[O\003\033[I\033[<0;2;1m\003");
    assert(p.events == 4 && p.ctrl == 1 && p.clicks == 1 && !s->finished);
    feed(s, "\033");
    assert(p.events == 4 && tidal_test_timeout(s));
    assert(p.events == 5 && p.last.kind == TIDAL_KEY && p.last.key.code == TIDAL_KEY_ESCAPE);
    assert(tidal_test_send(s, tidal_key_event(TIDAL_KEY_CHAR, 0x6771, 0)));
    assert(p.last.key.cp == 0x6771 && p.draws == 1);
    assert(tidal_test_step(s, 0) && p.draws == 2);
    feed(s, "qx");
    assert(s->finished && !s->error && p.last.key.cp == 'q');
    tidal_test_deinit(s);
}

static void split_paste(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    const tidal_event in = tidal_event_from_fields(TIDAL_FOCUS, 0, 1, 0, 0, 0);
    const tidal_event out = tidal_event_from_fields(TIDAL_FOCUS, 0, 0, 0, 0, 0);
    for (int guarded = 0; guarded < 2; ++guarded) {
        start(&p, guarded ? TIDAL_FOCUSED_INPUT : 0, 0);
        assert(tidal_test_step(s, 0));
        /* A complete native focus record can interrupt a VT paste. */
        feed(s, "\033[200");
        assert(tidal_test_send(s, out) && tidal_test_send(s, in));
        feed(s, "~x\033[201~\r\n");
        assert(tidal_test_send(s, out));
        feed(s, "\033[200~x");
        assert(tidal_test_send(s, in) && tidal_test_step(s, 0));
        feed(s, "y\033[201~\r\n");
        assert(p.enters == (guarded ? 0u : 4u));
        assert(p.pasted == (guarded ? 0u : 3u));
        assert(p.begins == (guarded ? 0u : 2u) && p.ends == p.begins);
        feed(s, "\r");
        feed(s, "\033[200");
        assert(tidal_test_send(s, in));
        feed(s, "~x\033[201~\r");
        assert(p.enters == (guarded ? 2u : 6u));
        assert(p.pasted == (guarded ? 1u : 4u));
        tidal_test_deinit(s);
    }
}

static void split_press(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    const tidal_event in = tidal_event_from_fields(TIDAL_FOCUS, 0, 1, 0, 0, 0);
    const tidal_event out = tidal_event_from_fields(TIDAL_FOCUS, 0, 0, 0, 0, 0);
    start(&p, TIDAL_FOCUSED_INPUT, 0);
    assert(tidal_test_step(s, 0));
    /* Repeating focus-in repaints without interrupting the report. */
    feed(s, "\033[<0;2;1");
    assert(tidal_test_send(s, in) && tidal_test_step(s, 0));
    feed(s, "M\033[<0;2;1m");
    assert(p.clicks == 1 && p.events == 3);
    feed(s, "\033[<0;2;1");
    assert(tidal_test_send(s, out) && tidal_test_step(s, 0));
    assert(tidal_test_send(s, in) && tidal_test_step(s, 0));
    feed(s, "M\033[<0;2;1m");
    assert(p.clicks == 1 && p.events == 5);
    feed(s, "\033[<0;2;1");
    assert(tidal_test_resize(s, 44, 5) && tidal_test_step(s, 0));
    feed(s, "M\r\n");
    feed(s, "\033[<0;2;1m\r\n");
    assert(p.clicks == 1 && !p.enters);
    feed(s, "\r");
    assert(p.enters == 1);
    tidal_test_deinit(s);
}

static void inline_input(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    memset(&p, 0, sizeof p);
    p.program.draw = draw;
    p.program.update = update;
    p.program.inline_rows = 2;
    p.program.flags = TIDAL_MAX_REDRAW_FPS(1);
    assert(tidal_test_init(s, &p.program, &p, 80, 24));
    assert(!tidal_test_resize(s, 10, 8193) && s->screen.w == 80);
    /* Inline mouse coordinates have no reliable origin, even when the
     * physical height changes without changing the drawable rows. */
    const uint32_t heights[] = {24, 20, 1, 2};
    for (size_t i = 0; i < sizeof heights / sizeof heights[0]; ++i) {
        feed(s, "\033[<0;2;1");
        assert(tidal_test_resize(s, 80, heights[i]) && tidal_test_step(s, 0));
        assert(s->drawn && s->bytes && s->screen.h == (heights[i] < 2 ? heights[i] : 2));
        feed(s, "M\033[<0;2;1m\r");
        assert(!p.clicks && p.events == i + 1 && p.enters == p.events);
        assert(tidal_test_send(s, tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 1, 0, 0)));
        assert(!p.clicks && p.events == p.enters);
    }
    tidal_test_deinit(s);
}

static void read_boundaries(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    start(&p, TIDAL_FOCUSED_INPUT, 0);
    p.router = tidal_focus_create(2);
    assert(p.router && tidal_test_step(s, 0));
    feed(s, "\033[200");
    assert(tidal_test_resize(s, 40, 5) && p.draws == 1);
    assert(tidal_test_step(s, 0) && p.draws == 2 && tidal_focus_current(p.router) == 2);
    uint8_t snapshot[40 * 5 + 4];
    uint32_t cell[14];
    assert(tidal_snapshot(s->ctx, snapshot, sizeof snapshot) == sizeof snapshot);
    assert(!memcmp(snapshot, "READY", 5));
    assert(tidal_cell_at(s->ctx, 1, 0, cell) && tidal_read_word(cell) == 'E');
    feed(s, "~old\033[201~\r\n");
    assert(!p.events);
    feed(s, "\r");
    assert(p.confirmed == 1 && p.target == 2);

    /* A Tab before a split opener selects the new owner. Reflow preserves it. */
    feed(s, "\t\033[200");
    assert(tidal_test_resize(s, 48, 5) && tidal_test_step(s, 0));
    feed(s, "~ok\033[201~\r");
    assert(p.target == 3 && p.confirmed == 2 && p.begins == 1 && p.pasted == 2 && p.ends == 1);
    feed(s, "\033[<0;2;1");
    tidal_focus_invalidate(p.router);
    assert(tidal_test_signal(s, TIDAL_WAKE) && tidal_test_step(s, 0));
    feed(s, "M\033[<0;2;1m");
    assert(!p.clicks && p.confirmed == 2);
    tidal_focus_destroy(p.router);
    tidal_test_deinit(s);
}

static void timing(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    start(&p, 0, 100);
    p.animate = 1;
    assert(tidal_test_step(s, 0) && p.draws == 1 && p.ticks == 1 && p.request == 1);
    assert(p.frame.seconds == 0 && p.frame.focused && !p.frame.reduced_motion);
    assert(!tidal_frame_info(s->ctx, &p.frame) && tidal_request_frame(s->ctx, 50) == UINT32_MAX);
    assert(tidal_test_step(s, 19) && !s->drawn && !s->bytes);
    assert(tidal_test_step(s, 1) && s->drawn && p.draws == 2 && p.ticks == 1);
    assert(p.frame.seconds > 0.019 && p.frame.seconds < 0.021);
    s->reduced_motion = 1;
    assert(tidal_test_signal(s, TIDAL_WAKE) && p.wakes == 1 && p.draws == 2);
    assert(tidal_test_step(s, 0) && p.frame.reduced_motion && !p.request);
    assert(tidal_test_signal(s, TIDAL_IDLE) && p.idles == 1);
    assert(tidal_test_step(s, 79) && !s->drawn && p.ticks == 1);
    assert(tidal_test_step(s, 1) && s->drawn && p.ticks == 2);
    s->reduced_motion = 0;
    feed(s, "\033[O");
    assert(tidal_test_step(s, 500) && !p.frame.focused && !p.request && p.ticks == 2);
    feed(s, "\033[I");
    assert(tidal_test_step(s, 0) && p.frame.focused && p.request == 1 && p.ticks == 3);
    tidal_test_deinit(s);
}

static void capped_redraws(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    unsigned fps = 239;
    assert(TIDAL_MAX_REDRAW_FPS(++fps) == (240u << TIDAL_MAX_REDRAW_FPS_SHIFT));
    assert(fps == 240 && !TIDAL_MAX_REDRAW_FPS(0));
    assert(!tidal_test_create(8, 2, 0, 0, TIDAL_MAX_REDRAW_FPS(256), 0));
    assert(!tidal_test_create(8, 2, 0, 0, TIDAL_MAX_REDRAW_FPS(-1), 0));

    start(&p, TIDAL_MAX_REDRAW_FPS(10) | TIDAL_MOUSE_HOVER, 0);
    assert(tidal_test_step(s, 0) && s->drawn);
    for (unsigned x = 1; x <= 9; ++x) {
        assert(tidal_test_send(s, tidal_mouse_event(TIDAL_MOUSE_NONE, TIDAL_MOUSE_MOVE, x, 0, 0)));
        assert(tidal_test_step(s, 10) && !s->drawn && !s->bytes);
    }
    assert(p.events == 9 && p.last.mouse.x == 9);
    assert(tidal_test_step(s, 10) && p.draws == 2);
    assert(tidal_test_step(s, 900) && !s->drawn);
    assert(tidal_test_signal(s, TIDAL_WAKE) && p.wakes == 1);
    assert(tidal_test_step(s, 0) && s->drawn);
    assert(tidal_test_signal(s, TIDAL_WAKE) && p.wakes == 2);
    assert(tidal_test_step(s, 99) && !s->drawn);
    assert(tidal_test_step(s, 1) && s->drawn);

    feed(s, "\033[O");
    assert(tidal_test_step(s, 0) && s->drawn && !p.frame.focused);
    feed(s, "\033[I");
    assert(tidal_test_step(s, 0) && s->drawn && p.frame.focused);
    feed(s, "\033[I");
    assert(tidal_test_resize(s, 80, 24) && tidal_test_step(s, 0) && !s->drawn);
    assert(tidal_test_resize(s, 40, 24) && tidal_test_step(s, 0) && s->drawn);
    feed(s, "x");
    assert(tidal_test_step(s, 1) && !s->drawn);
    feed(s, "q");
    assert(s->finished && !s->error && !tidal_test_step(s, 100));
    tidal_test_deinit(s);

    start(&p, TIDAL_MAX_REDRAW_FPS(10), 25);
    assert(tidal_test_step(s, 0) && p.ticks == 1 && s->drawn);
    assert(tidal_test_step(s, 25) && p.ticks == 2 && !s->drawn);
    assert(tidal_test_step(s, 975) && p.ticks == 3 && s->drawn);
    assert(tidal_test_step(s, 25) && p.ticks == 4 && !s->drawn);
    tidal_test_deinit(s);
}

static void failures(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    start(&p, 0, 0);
    p.reenter = 1;
    assert(tidal_test_step(s, 0) && p.draws == 1 && p.frame.seconds == 0);
    p.reenter = 1;
    feed(s, "a");
    assert(!p.wakes && p.events == 1 && s->screen.w == 80);
    p.fail_draw = 1;
    assert(!tidal_test_step(s, 0) && s->finished && s->error && *s->error);
    assert(!tidal_frame_info(s->ctx, &p.frame) && !tidal_test_step(s, 0) && p.draws == 2);
    tidal_test_deinit(s);
    start(&p, 0, 0);
    p.fail_update = 1;
    assert(!tidal_test_feed(s, "ab", 2) && s->finished && s->error && *s->error);
    assert(!tidal_test_step(s, 0) && !p.draws && p.events == 1);
    tidal_test_deinit(s);
}

static void invalid_inputs(void) {
    Probe p;
    tidal_test_screen *s = &p.screen;
    memset(&p, 0, sizeof p);
    assert(!tidal_test_init(s, &p.program, &p, 12, 2) && !s->ctx && s->error);
    tidal_test_deinit(s);
    p.program.draw = draw;
    p.program.update = update;
    p.program.inline_rows = 2;
    assert(!tidal_test_init(s, &p.program, &p, 36, 8193));
    assert(!s->ctx && s->error);
    tidal_test_deinit(s);
    p.program.mouse = 1;
    assert(!tidal_test_init(s, &p.program, &p, 36, 4));
    tidal_test_deinit(s);
    p.program.inline_rows = 0;
    p.program.sixel_cell_width = 8;
    assert(!tidal_test_init(s, &p.program, &p, 36, 4));
    tidal_test_deinit(s);

    start(&p, 0, 0);
    assert(tidal_test_step(s, 0) && s->drawn);
    assert(!tidal_test_feed(s, NULL, 1));
    assert(tidal_test_feed(s, NULL, 0));
    assert(!tidal_test_signal(s, TIDAL_EVENT));
    assert(!tidal_test_resize(s, 0, 80));
    assert(!tidal_test_resize(s, 4, 0));
    assert(s->screen.w == 80 && s->screen.h == 24);
    s->reduced_motion = 2;
    assert(!tidal_test_step(s, 1000));
    s->reduced_motion = 0;
    assert(tidal_test_step(s, 0) && !s->drawn && !s->error && !s->finished);
    feed(s, "\r");
    assert(tidal_test_step(s, 0) && s->drawn && !s->bytes);
    assert(p.frame.seconds == 0 && p.enters == 1 && p.events == 1);
    tidal_test_deinit(s);
    assert(!tidal_test_step(s, 0) && !tidal_test_feed(s, "\r", 1));
}

int main(void) {
    invalid_inputs();
    terminal_input();
    split_paste();
    split_press();
    inline_input();
    read_boundaries();
    timing();
    capped_redraws();
    failures();
    puts("PASS native test screen");
    return 0;
}
