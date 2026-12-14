/* C11 client for tests/c_app.py. The parent sends focus reports on a PTY. */
#include <tidal_app.h>
#undef NDEBUG /* The test exercises API calls inside assert even in optimized builds. */
#include <assert.h>
#include <math.h>
#include <string.h>

static void check_motion(void) {
    const tidal_bezier linear = {0, 0, 1, 1}, bad = {-1, 0, 1, 1};
    double x;
    assert(tidal_ease(NULL, .5, &x) && x > .80240338 && x < .80240339);
    assert(tidal_ease(&linear, 2, &x) && x == 1);
    assert(!tidal_ease(&bad, .5, &x) && !tidal_ease(NULL, NAN, &x) && x == 1);

    tidal_transition t;
    assert(tidal_transition_init(&t, 10));
    assert(tidal_transition_retarget(&t, 1, 30, 4, &linear));
    assert(tidal_transition_retarget(&t, 2, 30, 4, &linear) && t.start == 1);
    assert(tidal_transition_sample(&t, 3, 0, &x) == 1 && x == 20);
    assert(tidal_transition_retarget(&t, 3, 0, 2, &linear) && t.from == 20);
    assert(!tidal_transition_retarget(&t, 4, 100, -1, NULL));
    assert(tidal_transition_sample(&t, 4, 2, &x) == UINT32_MAX && x == 20);
    assert(tidal_transition_sample(&t, 4, 0, &x) == 1 && x == 10);
    assert(!tidal_transition_sample(&t, 4, 1, &x) && x == 0);
    assert(!tidal_transition_sample(&t, 4, 0, &x) && x == 0);
    assert(tidal_transition_retarget(&t, 5, 17, 0, NULL));
    assert(!tidal_transition_sample(&t, 5, 0, &x) && x == 17);
}

static void inactive(tidal_ctx *ctx) {
    tidal_frame f = {-1, 4, 8};
    assert(!tidal_frame_info(ctx, &f) && f.seconds == -1 && f.focused == 4 && f.reduced_motion == 8);
    assert(tidal_request_frame(ctx, 60) == UINT32_MAX);
}

/* No ticks, workers or input. A request is the only source of a second draw. */
static uint32_t check_poll(void) {
    tidal_app *app = tidal_app_open(0, 0);
    tidal_ctx *ctx = tidal_create(1, 1);
    uint32_t words[6];
    assert(app && ctx && !tidal_app_prepare_frame(app, ctx, TIDAL_IMAGES_CELLS));
    assert(tidal_app_next(app, 0, words) == TIDAL_DRAW);
    assert(!tidal_app_prepare_frame(app, ctx, TIDAL_IMAGES_CELLS)); /* wrong size */
    assert(tidal_resize(ctx, tidal_read_word(words), tidal_read_word(words + 1)));
    assert(tidal_set_mode(ctx, 2)); /* Honor the same NO_COLOR policy as tidal_run. */
    assert(!tidal_app_prepare_frame(app, ctx, UINT32_MAX));
    inactive(ctx);
    assert(tidal_app_prepare_frame(app, ctx, TIDAL_IMAGES_CELLS));
    tidal_frame first, next;
    assert(tidal_frame_info(ctx, &first) && first.focused && first.seconds >= 0 && isfinite(first.seconds));
    assert(tidal_request_frame(ctx, 0) == UINT32_MAX && tidal_request_frame(ctx, 241) == UINT32_MAX);
    assert(tidal_request_frame(ctx, 1) == !first.reduced_motion);
    assert(tidal_request_frame(ctx, 240) == !first.reduced_motion);
    assert(tidal_request_frame(ctx, 1) == !first.reduced_motion);
    assert(tidal_frame_info(ctx, &next) && next.seconds == first.seconds);
    assert(tidal_app_present(app, ctx));
    inactive(ctx);
    if (!first.reduced_motion) {
        /* Faster request wins. Poll has ample room without measuring elapsed time. */
        assert(tidal_app_poll(app, 0, words, NULL, 400) == TIDAL_DRAW);
        inactive(ctx);
        assert(tidal_app_prepare_frame(app, ctx, TIDAL_IMAGES_CELLS));
        assert(tidal_frame_info(ctx, &next) && next.seconds > first.seconds && isfinite(next.seconds));
        assert(tidal_app_present(app, ctx));
    }
    assert(tidal_app_poll(app, 0, words, NULL, 75) == TIDAL_IDLE);
    assert(tidal_app_close(app));
    inactive(ctx);
    tidal_destroy(ctx);
    return first.reduced_motion;
}

typedef struct {
    tidal_waker *waker;
    uint32_t focused, reduced, draws, ticks, wakes, paused_ticks;
    double seconds;
} model;

static int draw(void *data, tidal_ctx *ctx, tidal_rect area) {
    model *m = data;
    tidal_frame f;
    assert(tidal_frame_info(ctx, &f) && f.focused == m->focused && f.reduced_motion == m->reduced);
    assert(isfinite(f.seconds) && f.seconds >= m->seconds);
    const char *label;
    switch (m->draws++) {
    case 0:
        assert(m->ticks == 1 && !m->wakes);
        label = "boot";
        break;
    case 1:
        assert(m->ticks >= 2 && m->wakes == 1);
        label = "READY";
        break;
    case 2:
        assert(!f.focused && !tidal_request_frame(ctx, 240));
        label = "blur";
        break;
    case 3:
        assert(!f.focused && m->wakes == 2 && m->ticks == m->paused_ticks);
        label = "ASLEEP";
        break;
    case 4:
        assert(f.focused && m->ticks > m->paused_ticks);
        assert(tidal_request_frame(ctx, 60) == !m->reduced);
        label = m->reduced ? "still" : "back";
        break;
    case 5:
        assert(!m->reduced && f.seconds > m->seconds);
        label = "MOVED";
        break;
    default: return 0;
    }
    m->seconds = f.seconds;
    return tidal_text(ctx, 0, 0, area.w, label, (uint32_t)strlen(label), 0xffffff, 0, 0) != 0;
}

static enum tidal_action update(void *data, enum tidal_step step, const tidal_event *e) {
    model *m = data;
    if (step == TIDAL_TICK) {
        assert(m->focused);
        if (++m->ticks == 2) assert(tidal_waker_notify(m->waker));
    } else if (step == TIDAL_WAKE) {
        ++m->wakes;
        return TIDAL_REDRAW;
    } else if (step == TIDAL_IDLE && m->draws == 3) {
        /* A blurred frame must stay idle until explicitly woken. */
        assert(tidal_waker_notify(m->waker));
    } else if (step == TIDAL_EVENT && e->kind == TIDAL_FOCUS) {
        m->focused = e->focused;
        if (!m->focused) m->paused_ticks = m->ticks;
    } else if (step == TIDAL_EVENT && e->kind == TIDAL_KEY && e->key.cp == 'q') {
        return TIDAL_QUIT;
    }
    return TIDAL_IGNORE;
}

int main(void) {
    check_motion();
    model m = {.focused = 1, .reduced = check_poll()};
    m.waker = tidal_waker_create();
    tidal_program app = {.draw = draw, .update = update, .waker = m.waker,
                         .mouse = 1, .tick_ms = 25, .poll_ms = 75};
    assert(m.waker && !tidal_run(&app, &m));
    assert(m.draws == 6 - m.reduced);
    tidal_waker_destroy(m.waker);
    return 0;
}
