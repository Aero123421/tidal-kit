/* Exercise the installed C API with a real context, picker and text area. */
#include <tidal.h>
#undef NDEBUG /* The test exercises API calls inside assert even in optimized builds. */
#include <assert.h>
#include <stddef.h>
#include <stdio.h>

static uint32_t le(uint32_t n) {
    uint32_t word;
    unsigned char *p = (unsigned char *)&word;
    for (int i = 0; i < 4; ++i) p[i] = (unsigned char)(n >> (8 * i));
    return word;
}

static tidal_focus_result route(tidal_focus *focus, uint32_t tag, uint32_t code,
                                uint32_t cp, uint32_t mods, uint32_t x, uint32_t y) {
    uint32_t words[] = {le(tag), le(code), le(cp), le(mods), le(x), le(y)};
    tidal_focus_result result;
    assert(tidal_focus_event(focus, words, &result));
    return result;
}

static tidal_focus_result mouse(tidal_focus *focus, uint32_t kind, uint32_t x, uint32_t y) {
    return route(focus, TIDAL_MOUSE, TIDAL_MOUSE_LEFT, kind, 0, x, y);
}

static void navigation(tidal_ctx *ctx, tidal_focus *focus) {
    assert(tidal_resize(ctx, 20, 6));
    const tidal_focus_region controls[] = {
        {UINT32_MAX, {1, 1, 4, 2}, 0},
        {2, {5, 0, 1, 1}, 0},
        {3, {5, 1, 1, 1}, TIDAL_FOCUS_POINTER_ONLY},
        {4, {6, 2, 2, 1}, TIDAL_FOCUS_DISABLED},
        {5, {18, 2, UINT32_MAX, UINT32_MAX}, 0},
    };
    assert(!tidal_focus_neighbor(NULL, TIDAL_KEY_RIGHT));
    assert(tidal_focus_sync(focus, ctx, controls, 5, 0));
    assert(tidal_focus_set(focus, UINT32_MAX));
    assert(!tidal_focus_neighbor(focus, UINT32_MAX) && !tidal_focus_neighbor(focus, TIDAL_KEY_TAB));
    assert(tidal_focus_neighbor(focus, TIDAL_KEY_RIGHT) == 5);
    assert(tidal_focus_neighbor(focus, TIDAL_KEY_UP) == 2);
    assert(tidal_focus_current(focus) == UINT32_MAX);
    assert(tidal_focus_set(focus, 5));
    assert(!tidal_focus_neighbor(focus, TIDAL_KEY_RIGHT));
    assert(tidal_focus_neighbor(focus, TIDAL_KEY_LEFT) == UINT32_MAX);
    tidal_focus_invalidate(focus);
    assert(!tidal_focus_neighbor(focus, TIDAL_KEY_LEFT));
}

static void routing(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region controls[] = {
        {UINT32_MAX, {2, 1, 9, 3}, TIDAL_FOCUS_CAPTURE},
        {3, {8, 1, 2, 2}, TIDAL_FOCUS_DISABLED},
        {7, {20, 0, 1, 1}, 0}, /* entirely clipped */
        {42, {9, 2, UINT32_MAX, UINT32_MAX}, 0},
        {1, {2, 1, 4, 2}, TIDAL_FOCUS_MODAL},
    };
    assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
    assert(tidal_focus_current(focus) == UINT32_MAX);
    assert(!tidal_focus_hit(NULL, 9, 2));
    assert(!tidal_focus_hit(focus, UINT32_MAX, UINT32_MAX));
    assert(!tidal_focus_hit(focus, 8, 1)); /* covered by a disabled control */
    assert(tidal_focus_hit(focus, 9, 2) == 42);
    assert(tidal_focus_hit(focus, 3, 2) == UINT32_MAX);
    assert(tidal_focus_current(focus) == UINT32_MAX);
    tidal_rect b;
    assert(tidal_focus_bounds(focus, 42, &b));
    assert(b.x == 9 && b.y == 2 && b.w == 11 && b.h == 4);
    assert(!tidal_focus_bounds(focus, 7, &b) && !tidal_focus_bounds(focus, 3, &b) && b.x == 9);
    assert(!tidal_focus_set(focus, 7) && !tidal_focus_set(focus, 3));
    tidal_focus_result r = route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, TIDAL_SHIFT, 0, 0);
    assert(!r.target && r.focused == 42 && r.consumed);
    r = route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, TIDAL_CTRL, 0, 0);
    assert(r.target == 42 && !r.consumed);
    r = route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, 0, 0, 0);
    assert(!r.target && r.focused == UINT32_MAX && r.consumed);
    assert(!mouse(focus, TIDAL_MOUSE_PRESS, 8, 1).target);
    r = mouse(focus, TIDAL_MOUSE_PRESS, 9, 2);
    assert(r.target == 42 && r.focused == 42 && r.inside && r.consumed);
    r = mouse(focus, TIDAL_MOUSE_PRESS, 3, 2);
    assert(r.target == UINT32_MAX && r.captured == r.target && r.x == 1 && r.y == 1);
    assert(tidal_focus_hit(focus, 11, 4) == 42);
    assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
    r = mouse(focus, TIDAL_MOUSE_MOVE, UINT32_MAX, 0);
    assert(r.target == UINT32_MAX && !r.inside && r.x == 8 && r.y == 0);
    r = mouse(focus, TIDAL_MOUSE_RELEASE, 11, 4);
    assert(r.target == UINT32_MAX && !r.captured && !r.inside);
    assert(mouse(focus, TIDAL_MOUSE_MOVE, 11, 4).target == 42);

    /* Hover follows the cursor after cancellation. A still-held move
     * belongs to the interrupted drag, as does its eventual release. */
    for (int i = 0; i < 7; ++i) {
        controls[0].flags = TIDAL_FOCUS_CAPTURE;
        assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
        assert(mouse(focus, TIDAL_MOUSE_PRESS, 3, 2).captured == UINT32_MAX);
        switch (i) {
        case 0: assert(!route(focus, TIDAL_FOCUS, 0, 0, 0, 0, 0).captured); break;
        case 1: assert(tidal_focus_set(focus, 42)); break;
        case 2: assert(tidal_focus_sync(focus, ctx, controls + 1, 3, 0)); break;
        case 3: case 4:
            controls[0].flags = i == 3 ? TIDAL_FOCUS_DISABLED : 0;
            assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
            break;
        case 5:
            assert(tidal_focus_sync(focus, ctx, controls, 5, 1));
            assert(tidal_focus_current(focus) == 1 && !tidal_focus_set(focus, 42));
            assert(tidal_focus_hit(focus, 2, 1) == 1 && !tidal_focus_hit(focus, 11, 4));
            assert(!tidal_focus_bounds(focus, 42, &b));
            r = route(focus, TIDAL_MOUSE, TIDAL_MOUSE_NONE, TIDAL_MOUSE_MOVE, 0, 11, 4);
            assert(!r.target && !r.captured && r.consumed);
            assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
            assert(tidal_focus_current(focus) == UINT32_MAX);
            break;
        case 6: assert(route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, 0, 0, 0).focused == 42); break;
        }
        r = route(focus, TIDAL_MOUSE, TIDAL_MOUSE_NONE, TIDAL_MOUSE_MOVE, 0, 11, 4);
        assert(r.target == 42 && !r.captured);
        r = mouse(focus, TIDAL_MOUSE_MOVE, 11, 4);
        assert(!r.target && r.consumed);
        r = mouse(focus, TIDAL_MOUSE_RELEASE, 11, 4);
        assert(!r.target && r.consumed);
    }
    assert(tidal_focus_set(focus, 42));
    assert(tidal_focus_sync(focus, ctx, controls, 4, 1));
    assert(!tidal_focus_current(focus));
    r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.target && r.consumed);
    assert(tidal_focus_sync(focus, ctx, controls, 4, 0));
    assert(tidal_focus_current(focus) == 42);
}

static void covered(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region layers[] = {
        {1, {1, 1, 8, 4}, TIDAL_FOCUS_CAPTURE},
        {2, {1, 1, 4, 4}, TIDAL_FOCUS_DISABLED},
        {3, {5, 1, 4, 3}, TIDAL_FOCUS_DISABLED},
        {4, {5, 4, 4, 1}, TIDAL_FOCUS_DISABLED},
        {5, {1, 1, 8, 4}, 0},
    };
    tidal_rect b;
    assert(tidal_focus_sync(focus, ctx, layers, 3, 0));
    assert(tidal_focus_current(focus) == 1 && tidal_focus_hit(focus, 8, 4) == 1);
    assert(tidal_focus_bounds(focus, 1, &b) && b.w == 8 && b.h == 4);
    tidal_focus_result r = mouse(focus, TIDAL_MOUSE_PRESS, 2, 2);
    assert(!r.target && r.consumed);
    assert(!mouse(focus, TIDAL_MOUSE_PRESS, 0, 0).consumed);
    assert(mouse(focus, TIDAL_MOUSE_PRESS, 8, 4).captured == 1);

    /* The union of three disabled layers hides the last exposed strip. */
    assert(tidal_focus_sync(focus, ctx, layers, 4, 0));
    assert(!tidal_focus_current(focus) && !tidal_focus_set(focus, 1));
    assert(!tidal_focus_bounds(focus, 1, &b));
    r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.target && !r.captured);
    assert(!route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, 0, 0, 0).focused);

    /* Don't hand a cancelled gesture to a replacement under the pointer. */
    assert(tidal_focus_sync(focus, ctx, layers, 5, 0));
    assert(tidal_focus_current(focus) == 5 && !tidal_focus_set(focus, 1));
    assert(route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target == 5);
    r = mouse(focus, TIDAL_MOUSE_MOVE, 8, 4);
    assert(!r.target && r.consumed);
    r = mouse(focus, TIDAL_MOUSE_RELEASE, 8, 4);
    assert(!r.target && r.consumed);
    assert(mouse(focus, TIDAL_MOUSE_PRESS, 8, 4).target == 5);

    /* Evaluate only the active scope, even with interleaved paint order. */
    layers[0].flags = TIDAL_FOCUS_MODAL;
    layers[1].flags |= TIDAL_FOCUS_MODAL;
    assert(tidal_focus_sync(focus, ctx, layers, 5, 1));
    assert(tidal_focus_current(focus) == 1 && tidal_focus_hit(focus, 8, 4) == 1);
    layers[2].flags |= TIDAL_FOCUS_MODAL;
    layers[3].flags |= TIDAL_FOCUS_MODAL;
    assert(tidal_focus_sync(focus, ctx, layers, 5, 1));
    r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.focused && !r.target && r.consumed);
    assert(tidal_focus_sync(focus, ctx, layers + 4, 1, 0));
    assert(tidal_focus_current(focus) == 5);

    /* Shrinking can make a previously partial cover complete. */
    layers[0].flags = 0;
    layers[1].flags = TIDAL_FOCUS_DISABLED;
    assert(tidal_focus_sync(focus, ctx, layers, 2, 0));
    assert(tidal_focus_current(focus) == 1);
    assert(tidal_resize(ctx, 5, 6) && tidal_focus_sync(focus, ctx, layers, 2, 0));
    assert(!tidal_focus_current(focus));
    assert(tidal_resize(ctx, 20, 6) && tidal_focus_sync(focus, ctx, layers, 2, 0));
    assert(tidal_focus_current(focus) == 1);
}

static void invalid(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region region = {10, {0, 0, 4, 1}, 0};
    uint32_t words[] = {le(TIDAL_KEY), le(TIDAL_KEY_TAB), 0, 0, 0, 0};
    tidal_focus_result r = { .target = 123 };
    tidal_focus_invalidate(NULL);
    tidal_focus_invalidate(focus);
    assert(!tidal_focus_event(focus, words, &r) && r.target == 123);
    assert(!tidal_focus_sync(focus, ctx, NULL, 1, 0));
    assert(!tidal_focus_sync(focus, ctx, &region, 1, 2));
    assert(!tidal_focus_sync(focus, NULL, &region, 1, 0));
    tidal_focus_region too_many[6] = {0};
    assert(!tidal_focus_sync(focus, ctx, too_many, 6, 0));
    assert(tidal_focus_sync(focus, ctx, &region, 1, 0));
    assert(tidal_focus_current(focus) == 10 && !tidal_focus_set(focus, 0));
    const uint32_t bad[][6] = {
        {0}, {TIDAL_KEY, 99}, {TIDAL_KEY, 0, 0xd800}, {TIDAL_MOUSE, 8},
        {TIDAL_MOUSE, 0, 3}, {TIDAL_KEY, 0, 0, 8}, {TIDAL_FOCUS, 0, 2}, {TIDAL_PASTE_BYTE, 0, 256}
    };
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i) {
        for (int j = 0; j < 6; ++j) words[j] = le(bad[i][j]);
        assert(!tidal_focus_event(focus, words, &r));
        assert(r.target == 123 && tidal_focus_current(focus) == 10);
    }
    tidal_focus_region duplicate[] = {region, region};
    assert(!tidal_focus_sync(focus, ctx, duplicate, 2, 0));
    words[0] = le(TIDAL_PASTE_END);
    tidal_focus_invalidate(focus);
    assert(!tidal_focus_event(focus, words, &r) && r.target == 123);
    assert(!tidal_focus_current(focus) && !tidal_focus_set(focus, 10));
    region.flags = 16;
    assert(!tidal_focus_sync(focus, ctx, &region, 1, 0));
    region.flags = TIDAL_FOCUS_MODAL;
    assert(!tidal_focus_sync(focus, ctx, &region, 1, 0));
    region.flags = 0;
    region.id = 0;
    assert(!tidal_focus_sync(focus, ctx, &region, 1, 0));
    assert(tidal_focus_sync(focus, ctx, NULL, 0, 0));
    r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.target && !r.focused && !r.consumed);
}

static void retired(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region fields[] = {
        {10, {0, 0, 4, 1}, 0}, {11, {4, 0, 4, 1}, TIDAL_FOCUS_CAPTURE},
        {12, {4, 0, 4, 1}, TIDAL_FOCUS_CAPTURE | TIDAL_FOCUS_MODAL}
    };
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(mouse(focus, TIDAL_MOUSE_PRESS, 4, 0).captured == 11);
    assert(tidal_focus_pressed(focus) == 11);
    tidal_focus_invalidate(focus);
    tidal_rect bounds;
    assert(!tidal_focus_current(focus) && !tidal_focus_pressed(focus));
    assert(!tidal_focus_hit(focus, 4, 0) && !tidal_focus_bounds(focus, 11, &bounds));
    assert(!tidal_focus_set(focus, 10));
    tidal_focus_result r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(r.consumed && !r.target && !r.focused && !r.captured && !r.inside && !r.x && !r.y);
    assert(tidal_focus_sync(focus, ctx, fields, 3, 1));
    assert(tidal_focus_current(focus) == 12);
    assert(!mouse(focus, TIDAL_MOUSE_RELEASE, 4, 0).target);
    assert(!tidal_focus_confirmed(focus));
    assert(route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target == 12);
    assert(tidal_focus_confirmed(focus) == 12);
    tidal_focus_invalidate(focus);
    assert(!tidal_focus_confirmed(focus));
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(tidal_focus_current(focus) == 11);
    assert(route(focus, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0).target == 11);
    tidal_focus_invalidate(focus);
    tidal_focus_invalidate(focus);
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(tidal_focus_current(focus) == 11);
    r = route(focus, TIDAL_PASTE_END, 0, 0, 0, 0, 0);
    assert(!r.target && r.consumed);
}

static void children(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region fields[] = {{5, {2, 1, 6, 4}, 0}, {6, {10, 1, 9, 4}, TIDAL_FOCUS_CAPTURE}};
    tidal_picker *picker = tidal_picker_create((const uint8_t *)"A\0B", 4);
    tidal_textarea *editor = tidal_textarea_create((const uint8_t *)"Draft", 5, 32);
    assert(picker && editor && tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(tidal_picker_draw(picker, ctx, &fields[0].area, 1, NULL));
    assert(tidal_textarea_draw(editor, ctx, &fields[1].area, 0, NULL));
    uint32_t press[] = {le(TIDAL_MOUSE), le(TIDAL_MOUSE_LEFT), le(TIDAL_MOUSE_PRESS), 0, le(3), le(3)};
    tidal_focus_result r;
    assert(tidal_focus_event(focus, press, &r) && r.target == 5 && r.x == 1 && r.y == 2);
    assert(tidal_picker_event(picker, press) == TIDAL_PICK_CHANGED && tidal_picker_selected(picker) == 2);
    press[4] = le(11);
    press[5] = le(1);
    assert(tidal_focus_event(focus, press, &r) && r.target == 6 && r.captured == 6 && r.x == 1 && r.y == 0);
    assert(tidal_textarea_event(editor, press) == TIDAL_EDIT_MOVED);
    uint32_t state[5];
    assert(tidal_textarea_state(editor, state) && state[1] == 1);

    /* A blur is forwarded, so the child rejects the interrupted paste. */
    uint32_t paste[][6] = {
        {le(TIDAL_PASTE_BEGIN)}, {le(TIDAL_PASTE_BYTE), 0, le('X')},
        {le(TIDAL_FOCUS)}, {le(TIDAL_PASTE_END)}
    };
    for (int i = 0; i < 4; ++i) {
        assert(tidal_focus_event(focus, paste[i], &r) && r.target == 6);
        uint32_t edit = tidal_textarea_event(editor, paste[i]);
        if (i == 3) assert(edit == TIDAL_EDIT_REJECTED);
    }
    assert(tidal_textarea_text(editor, NULL, 0) == 5);
    /* A displaced tail never reaches another control or a re-focused owner. */
    assert(tidal_focus_event(focus, paste[0], &r) && r.target == 6);
    assert(tidal_focus_set(focus, 5));
    assert(tidal_focus_event(focus, paste[1], &r) && !r.target && r.consumed);
    assert(tidal_focus_set(focus, 6));
    assert(tidal_focus_event(focus, paste[3], &r) && !r.target && r.consumed);
    assert(tidal_resize(ctx, 8, 6));
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(!tidal_focus_current(focus));
    r = route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(r.consumed && !r.target && !tidal_focus_confirmed(focus));
    assert(tidal_resize(ctx, 20, 6));
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(tidal_focus_current(focus) == 6);
    assert(tidal_focus_set(focus, 5));
    assert(tidal_resize(ctx, 8, 6));
    fields[0].area.w = 0;
    assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
    assert(!tidal_focus_current(focus));
    tidal_textarea_destroy(editor);
    tidal_picker_destroy(picker);
}

static void shortcuts(tidal_ctx *ctx, tidal_focus *focus) {
    tidal_focus_region items[] = {
        {8, {0, 0, 10, 1}, 0},
        {9, {0, 1, 10, 1}, TIDAL_FOCUS_CAPTURE | TIDAL_FOCUS_POINTER_ONLY},
        {10, {0, 2, 10, 1}, 0},
    };
    tidal_rect bounds;
    assert(tidal_focus_sync(focus, ctx, items, 3, 0));
    assert(tidal_focus_current(focus) == 8);
    assert(tidal_focus_bounds(focus, 9, &bounds) && bounds.y == 1);
    assert(tidal_focus_hit(focus, 3, 1) == 9 && !tidal_focus_set(focus, 9));
    tidal_focus_result r = mouse(focus, TIDAL_MOUSE_PRESS, 3, 1);
    assert(r.target == 9 && r.captured == 9 && r.focused == 8);
    assert(tidal_focus_sync(focus, ctx, items, 3, 0));
    assert(tidal_focus_pressed(focus) == 9);
    assert(mouse(focus, TIDAL_MOUSE_MOVE, 1, 2).target == 9 && !tidal_focus_pressed(focus));
    r = mouse(focus, TIDAL_MOUSE_RELEASE, 2, 1);
    assert(r.target == 9 && !r.captured && r.focused == 8 && tidal_focus_confirmed(focus) == 9);
    assert(route(focus, TIDAL_KEY, TIDAL_KEY_CHAR, 'a', 0, 0, 0).target == 8);
    assert(!tidal_focus_confirmed(focus));

    assert(mouse(focus, TIDAL_MOUSE_PRESS, 0, 1).captured == 9);
    r = route(focus, TIDAL_MOUSE, TIDAL_MOUSE_NONE, TIDAL_MOUSE_MOVE, 0, 2, 2);
    assert(r.target == 10 && r.inside && r.focused == 8 && !r.captured && !tidal_focus_pressed(focus));
    r = route(focus, TIDAL_MOUSE, TIDAL_MOUSE_NONE, TIDAL_MOUSE_MOVE, 0, 0, 0);
    assert(r.target == 8 && r.inside);
    r = mouse(focus, TIDAL_MOUSE_RELEASE, 1, 2);
    assert(!r.target && r.consumed && !tidal_focus_confirmed(focus));

    assert(mouse(focus, TIDAL_MOUSE_PRESS, 0, 1).captured == 9);
    r = route(focus, TIDAL_KEY, TIDAL_KEY_TAB, 0, 0, 0, 0);
    assert(r.focused == 10 && !r.captured && !tidal_focus_pressed(focus));
    assert(tidal_focus_set(focus, 8));
    r = mouse(focus, TIDAL_MOUSE_RELEASE, 2, 1);
    assert(!r.target && r.consumed && !tidal_focus_confirmed(focus));

    /* The only item can still be clicked in a pointer-only frame. */
    assert(tidal_focus_sync(focus, ctx, items + 1, 1, 0));
    assert(!tidal_focus_current(focus));
    assert(mouse(focus, TIDAL_MOUSE_PRESS, 1, 1).captured == 9);
    assert(tidal_focus_sync(focus, ctx, items + 1, 1, 0));
    assert(mouse(focus, TIDAL_MOUSE_RELEASE, 1, 1).target == 9);
    assert(tidal_focus_confirmed(focus) == 9);
    assert(!route(focus, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target);
    assert(!tidal_focus_confirmed(focus));
}

static void lifetime(void) {
    const tidal_focus_region buttons[] = {
        {1, {0, 0, 5, 1}, TIDAL_FOCUS_CAPTURE},
        {2, {10, 0, 8, 1}, TIDAL_FOCUS_CAPTURE},
    };
    tidal_ctx *a = tidal_create(20, 2);
    tidal_ctx *b = tidal_create(20, 2);
    tidal_focus *f = tidal_focus_create(2);
    tidal_focus *g = tidal_focus_create(2);
    assert(a && b && f && g);
    assert(tidal_focus_sync(f, a, buttons, 2, 0));
    assert(tidal_focus_sync(g, a, buttons, 2, 0));
    assert(tidal_focus_button_caption(f, 2, "Save", 4) == TIDAL_CAPTION_FULL);
    assert(mouse(f, TIDAL_MOUSE_PRESS, 11, 0).captured == 2);
    assert(route(g, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target == 1);
    assert(tidal_focus_confirmed(g) == 1);
    /* Managed loops can ask for the current size again each draw. */
    assert(tidal_resize(a, 20, 2));
    assert(!tidal_resize(a, 0, 0));
    assert(tidal_focus_pressed(f) == 2 && tidal_focus_hit(f, 11, 0) == 2);
    assert(tidal_resize(a, 5, 1));
    tidal_rect box = {0, 0, 777, 0};
    assert(!tidal_focus_current(f) && !tidal_focus_pressed(f));
    assert(!tidal_focus_confirmed(g) && !tidal_focus_hit(f, 11, 0));
    assert(!tidal_focus_set(f, 2) && !tidal_focus_neighbor(f, TIDAL_KEY_LEFT));
    assert(tidal_focus_button_caption(f, 2, "Save", 4) == TIDAL_CAPTION_HIDDEN);
    assert(!tidal_focus_bounds(f, 2, &box) && box.w == 777);
    assert(tidal_resize(a, 20, 2));
    tidal_focus_result r = route(g, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.target && !r.focused && r.consumed && !tidal_focus_confirmed(g));
    assert(tidal_focus_sync(f, a, buttons, 2, 0));
    assert(tidal_focus_current(f) == 2);
    r = mouse(f, TIDAL_MOUSE_RELEASE, 11, 0);
    assert(!r.target && r.consumed && !tidal_focus_confirmed(f));
    assert(mouse(f, TIDAL_MOUSE_PRESS, 11, 0).captured == 2);
    assert(tidal_focus_sync(f, b, buttons, 2, 0));
    r = mouse(f, TIDAL_MOUSE_RELEASE, 11, 0);
    assert(!r.target && r.consumed && !tidal_focus_confirmed(f));
    assert(route(f, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0).target == 2);
    assert(tidal_focus_sync(f, a, buttons, 2, 0));
    r = route(f, TIDAL_PASTE_END, 0, 0, 0, 0, 0);
    assert(!r.target && r.consumed);
    /* A paste follows a retained editor if no bytes arrived while stale. */
    assert(route(f, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0).target == 2);
    assert(tidal_resize(a, 21, 2));
    assert(tidal_focus_sync(f, a, buttons, 2, 0));
    assert(route(f, TIDAL_PASTE_BYTE, 0, 'a', 0, 0, 0).target == 2);
    assert(route(f, TIDAL_PASTE_END, 0, 0, 0, 0, 0).target == 2);
    assert(route(f, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0).target == 2);
    assert(tidal_resize(a, 20, 2));
    r = route(f, TIDAL_PASTE_BYTE, 0, 'b', 0, 0, 0);
    assert(r.consumed && !r.target);
    assert(tidal_focus_sync(f, a, buttons, 2, 0));
    r = route(f, TIDAL_PASTE_END, 0, 0, 0, 0, 0);
    assert(!r.target && r.consumed);
    assert(tidal_focus_sync(g, a, buttons, 2, 0));
    tidal_destroy(a);
    assert(!tidal_focus_current(f) && !tidal_focus_hit(g, 0, 0));
    r = route(f, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0);
    assert(!r.target && r.consumed && !tidal_focus_confirmed(f));
    tidal_focus_destroy(g);
    assert(tidal_focus_sync(f, b, buttons, 2, 0));
    assert(route(f, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target == 2);
    assert(tidal_focus_confirmed(f) == 2);
    tidal_focus_destroy(f);
    tidal_destroy(b);
}

static void caption(tidal_ctx *ctx, tidal_focus *focus) {
    const tidal_focus_region buttons[] = {
        {1, {0, 0, 12, 3}, TIDAL_FOCUS_CAPTURE},
        {2, {19, 0, 8, 1}, TIDAL_FOCUS_CAPTURE},
        {3, {4, 1, 2, 1}, TIDAL_FOCUS_DISABLED},
        {4, {6, 1, 2, 1}, TIDAL_FOCUS_DISABLED},
    };
    const char *label = "保存";
    assert(tidal_focus_sync(focus, ctx, buttons, 2, 0));
    assert(tidal_focus_button_caption(focus, 1, label, 6) == TIDAL_CAPTION_FULL);
    assert(tidal_focus_button_caption(focus, 2, label, 6) == TIDAL_CAPTION_HIDDEN);
    assert(tidal_focus_button_caption(focus, 2, "Save", 4) == TIDAL_CAPTION_PARTIAL);
    assert(tidal_focus_button_caption(focus, 1, NULL, 1) == TIDAL_CAPTION_HIDDEN);
    assert(tidal_focus_button_caption(focus, 1, label, 5) == TIDAL_CAPTION_HIDDEN);
    assert(tidal_focus_button_caption(focus, 1, label, UINT32_MAX) == TIDAL_CAPTION_HIDDEN);
    assert(tidal_focus_sync(focus, ctx, buttons, 3, 0));
    assert(tidal_focus_button_caption(focus, 1, label, 6) == TIDAL_CAPTION_PARTIAL);
    assert(tidal_focus_sync(focus, ctx, buttons, 4, 0));
    assert(tidal_focus_hit(focus, 0, 1) == 1); /* exposed padding */
    assert(tidal_focus_button_caption(focus, 1, label, 6) == TIDAL_CAPTION_HIDDEN);
}

static void nested(tidal_ctx *ctx, tidal_focus *f) {
    const uint32_t buttons = TIDAL_FOCUS_CAPTURE | TIDAL_FOCUS_MODAL;
    tidal_focus_region home[] = {{10, {0, 0, 8, 1}, 0}, {11, {8, 0, 8, 1}, 0}};
    tidal_focus_region review[] = {{20, {0, 2, 8, 1}, buttons}, {21, {8, 2, 8, 1}, buttons}};
    const tidal_focus_region help = {30, {0, 4, 8, 1}, buttons};
    uint32_t path[] = {1, 7};
    assert(tidal_resize(ctx, 20, 6));
    assert(tidal_focus_sync_path(f, ctx, home, 2, NULL, 0));
    assert(tidal_focus_set(f, 11));
    /* A boolean dialog can open a second dialog and later regain focus. */
    assert(tidal_focus_sync(f, ctx, review, 2, 1) && tidal_focus_set(f, 21));
    tidal_focus_invalidate(f);
    assert(!route(f, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target);
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(tidal_focus_current(f) == 30);
    assert(!tidal_focus_hit(f, 10, 2));
    assert(tidal_focus_sync_path(f, ctx, review, 2, path, 1));
    assert(tidal_focus_current(f) == 21);
    /* Layout temporarily clips the return target. Never confirm its neighbor. */
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(tidal_resize(ctx, 8, 6) && tidal_focus_sync(f, ctx, review, 2, 1));
    assert(!tidal_focus_current(f));
    assert(!route(f, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).target);
    assert(tidal_resize(ctx, 20, 6) && tidal_focus_sync_path(f, ctx, review, 2, path, 1));
    assert(tidal_focus_current(f) == 21);
    /* A new sibling with the same controls does not inherit selection. */
    assert(tidal_focus_sync_path(f, ctx, review, 2, path, 2));
    assert(tidal_focus_current(f) == 20 && tidal_focus_set(f, 21));
    path[1] = 8;
    assert(tidal_focus_sync_path(f, ctx, review, 2, path, 2));
    assert(tidal_focus_current(f) == 20);
    assert(tidal_focus_sync(f, ctx, review, 2, 1) && tidal_focus_current(f) == 21);
    /* An empty top still prevents fallthrough to the background. */
    assert(tidal_focus_sync_path(f, ctx, home, 2, path, 2));
    assert(!tidal_focus_current(f));
    assert(route(f, TIDAL_KEY, TIDAL_KEY_ENTER, 0, 0, 0, 0).consumed);
    assert(!mouse(f, TIDAL_MOUSE_PRESS, 2, 0).target);
    review[1].flags |= TIDAL_FOCUS_DISABLED;
    assert(tidal_focus_sync(f, ctx, review, 2, 1) && tidal_focus_current(f) == 20);
    review[1].flags = buttons;
    /* Replacing an ancestor must cancel all input even if the active dialog,
     * control ID and rectangle are byte-for-byte identical. */
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(mouse(f, TIDAL_MOUSE_PRESS, 1, 4).captured == 30);
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(tidal_focus_pressed(f) == 30);
    path[0] = UINT32_MAX;
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(!tidal_focus_pressed(f) && !tidal_focus_captured(f));
    assert(!mouse(f, TIDAL_MOUSE_RELEASE, 1, 4).target);
    assert(!tidal_focus_confirmed(f));
    assert(route(f, TIDAL_PASTE_BEGIN, 0, 0, 0, 0, 0).target == 30);
    path[0] = 9;
    assert(tidal_focus_sync_path(f, ctx, &help, 1, path, 2));
    assert(!route(f, TIDAL_PASTE_BYTE, 0, 'a', 0, 0, 0).target);
    assert(!route(f, TIDAL_PASTE_END, 0, 0, 0, 0, 0).target);
    assert(tidal_focus_sync(f, ctx, home, 2, 0) && tidal_focus_current(f) == 11);
}

static void path_limits(tidal_ctx *ctx, tidal_focus *f) {
    uint32_t path[TIDAL_FOCUS_MAX_DEPTH];
    tidal_focus_region root[] = {{100, {0, 0, 4, 1}, 0}, {101, {4, 0, 4, 1}, 0}};
    tidal_focus_region top = {100, {2, 2, 4, 1}, TIDAL_FOCUS_MODAL};
    for (uint32_t i = 0; i < TIDAL_FOCUS_MAX_DEPTH; ++i) path[i] = 100 + i;
    for (int i = 0; i < 6; ++i) {
        assert(tidal_focus_sync(f, ctx, root, 2, 0) && tidal_focus_current(f) == 100);
        assert(tidal_focus_set(f, 101));
        assert(tidal_focus_sync_path(f, ctx, &top, 1, path, TIDAL_FOCUS_MAX_DEPTH));
        assert(tidal_focus_current(f) == 100);
        switch (i) {
        case 0: assert(!tidal_focus_sync_path(f, ctx, &top, 1, NULL, 1)); break;
        case 1: assert(!tidal_focus_sync_path(f, ctx, &top, 1, path, UINT32_MAX)); break;
        case 2: assert(!tidal_focus_sync_path(f, ctx, &top, 1, (uint32_t[]){100, 100}, 2)); break;
        case 3: assert(!tidal_focus_sync_path(f, ctx, &top, 1, (uint32_t[]){100, 0}, 2)); break;
        case 4: assert(!tidal_focus_sync_path(f, ctx, &top, 1, NULL, 0)); break;
        case 5: assert(!tidal_focus_sync(f, ctx, &top, 1, 2)); break;
        }
        assert(!tidal_focus_current(f) && !tidal_focus_hit(f, 2, 2));
    }
    assert(tidal_focus_sync_path(f, ctx, root, 2, NULL, 0) && tidal_focus_current(f) == 100);
}

/* One raw read, including any data replayed after a false paste delimiter.
 * Dispatch synchronously so a Tab can move focus before a trailing prefix. */
static unsigned feed(tidal_ctx *ctx, tidal_focus *focus, void *parser, const char *text,
                     size_t len, uint32_t *last) {
    assert(len && tidal_parser_begin_read(parser, ctx));
    unsigned n = 0;
    uint32_t words[6];
    for (size_t i = 0; i < len; ++i) {
        uint32_t action = (unsigned char)text[i];
        while (tidal_parser_step(parser, action, words)) {
            tidal_focus_result r;
            assert(tidal_focus_event(focus, words, &r));
            action = TIDAL_DRAIN;
            *last = r.target;
            ++n;
        }
    }
    assert(tidal_parser_end_read(parser, ctx));
    return n;
}

static void split_input(tidal_ctx *ctx, tidal_focus *focus) {
    const uint32_t size = tidal_parser_size();
    unsigned char *raw = (unsigned char *)tidal_alloc(size + 1);
    assert(raw);
    void *parser = raw + 1; /* An opaque byte buffer needs no alignment. */
    assert(tidal_parser_reset(parser));
    assert(!tidal_parser_begin_read(NULL, ctx) && !tidal_parser_begin_read(parser, NULL));
    assert(!tidal_parser_end_read(NULL, ctx) && !tidal_parser_end_read(parser, NULL));
    uint32_t last = 0;
    tidal_focus_region fields[] = {
        {41, {0, 0, 4, 1}, TIDAL_FOCUS_CAPTURE}, {42, {4, 0, 4, 1}, TIDAL_FOCUS_CAPTURE}
    };
    assert(tidal_resize(ctx, 20, 6) && tidal_focus_sync(focus, ctx, fields, 2, 0));
    const char paste[] = "\033[200~old\033[20?\033[201~\r";
    const size_t n = sizeof paste - 1;
    for (size_t cut = 1; cut < sizeof "\033[200~" - 1; ++cut) {
        assert(tidal_focus_set(focus, 41));
        assert(!feed(ctx, focus, parser, paste, cut, &last));
        assert(tidal_focus_set(focus, 42));
        assert(!feed(ctx, focus, parser, paste + cut, n - cut, &last));
        assert(feed(ctx, focus, parser, "\r", 1, &last) == 1 && last == 42);

        /* The original owner survives reflow. All 8 data bytes, including
         * the false delimiter, must pass between begin and end. */
        assert(!feed(ctx, focus, parser, paste, cut, &last));
        assert(tidal_resize(ctx, (uint32_t)(20 + cut), 6));
        assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
        assert(feed(ctx, focus, parser, paste + cut, n - cut, &last) == 11 && last == 42);

        assert(tidal_focus_set(focus, 41));
        const char after_tab[] = "\t\033[200~";
        assert(feed(ctx, focus, parser, after_tab, cut + 1, &last) == 1);
        assert(tidal_focus_current(focus) == 42);
        assert(feed(ctx, focus, parser, paste + cut, n - cut, &last) == 11 && last == 42);
    }
    /* A delivered begin needs its matching end. A Tab in the same read
     * selected the owner before the opener, so a normal submit still works. */
    const char tab_begin[] = "\t\033[200~";
    const char begin[] = "\033[200~";
    const char submit[] = "X\033[201~\r";
    const char orphan[] = "X\033[201~\r\n";
    const char fresh[] = "X\033[201~\r\n!\r";
    assert(tidal_focus_set(focus, 41));
    assert(feed(ctx, focus, parser, tab_begin, sizeof tab_begin - 1, &last) == 2 && last == 42);
    assert(feed(ctx, focus, parser, submit, sizeof submit - 1, &last) == 3 && last == 42);
    assert(tidal_focus_confirmed(focus) == 42);

    /* After a replacement, X and end remain framed but orphaned. Only
     * adjacent CR/LF in this read are suppressed, never a fresh Enter. */
    assert(feed(ctx, focus, parser, begin, sizeof begin - 1, &last) == 1 && last == 42);
    assert(tidal_focus_set(focus, 41));
    assert(feed(ctx, focus, parser, orphan, sizeof orphan - 1, &last) == 2 && !last);
    assert(!tidal_focus_confirmed(focus));
    assert(feed(ctx, focus, parser, "\r", 1, &last) == 1 && tidal_focus_confirmed(focus) == 41);
    assert(feed(ctx, focus, parser, begin, sizeof begin - 1, &last) == 1 && last == 41);
    assert(tidal_focus_set(focus, 42));
    assert(feed(ctx, focus, parser, fresh, sizeof fresh - 1, &last) == 4 && last == 42);
    assert(tidal_focus_confirmed(focus) == 42);

    const char mouse_pair[] = "\033[<0;2;1M\033[<0;2;1m";
    for (size_t cut = 1; cut < sizeof "\033[<0;2;1M" - 1; ++cut) {
        assert(!feed(ctx, focus, parser, mouse_pair, cut, &last));
        tidal_focus_invalidate(focus);
        assert(tidal_focus_sync(focus, ctx, fields, 2, 0));
        assert(!feed(ctx, focus, parser, mouse_pair + cut, sizeof mouse_pair - 1 - cut, &last));
        assert(feed(ctx, focus, parser, mouse_pair, sizeof mouse_pair - 1, &last) == 2);
        assert(tidal_focus_confirmed(focus) == 41);
    }
    tidal_free(raw, size + 1);
}

int main(void) {
    lifetime();
    assert(!tidal_focus_create(0) && !tidal_focus_create(1025));
    tidal_focus_destroy(NULL);
    tidal_focus *maximum = tidal_focus_create(1024);
    assert(maximum);
    tidal_focus_destroy(maximum);
    tidal_focus *focus = tidal_focus_create(5);
    tidal_ctx *ctx = tidal_create(20, 6);
    assert(ctx && focus);
    invalid(ctx, focus);
    routing(ctx, focus);
    covered(ctx, focus);
    retired(ctx, focus);
    children(ctx, focus);
    shortcuts(ctx, focus);
    navigation(ctx, focus);
    caption(ctx, focus);
    nested(ctx, focus);
    path_limits(ctx, focus);
    split_input(ctx, focus);
    tidal_destroy(ctx);
    tidal_focus_destroy(focus);
    puts("PASS native focus routing");
    return 0;
}
