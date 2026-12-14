/* C11 consumer. Exercise frame-local input with no renderer or terminal. */
#include <tidal.h>
#undef NDEBUG /* The test exercises API calls inside assert even in optimized builds. */
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t send(tidal_split *s, const uint32_t words[6], uint32_t focused) {
    uint32_t raw[6];
    unsigned char *p = (unsigned char *)raw;
    for (int i = 0; i < 6; ++i)
        for (int b = 0; b < 4; ++b)
            *p++ = (unsigned char)(words[i] >> (b * 8));
    return tidal_split_event(s, raw, focused);
}

static void layout(tidal_split *s, uint32_t width, uint32_t a, uint32_t b) {
    tidal_rect out[3], region = {5, 2, width, 10};
    assert(tidal_split_layout(s, &region, TIDAL_COLUMNS, 8, 12, 40, TIDAL_KEEP_SECOND, out));
    assert(out[0].x == 5 && out[0].w == a);
    assert(out[1].x == 5 + a && out[1].w == width - a - b);
    assert(out[2].x == 5 + width - b && out[2].w == b);
    for (int i = 0; i < 3; ++i) assert(out[i].y == 2 && out[i].h == 10);
}

int main(void) {
    tidal_split s = {0};
    uint32_t right[6] = {TIDAL_KEY, TIDAL_KEY_RIGHT, 0, TIDAL_SHIFT};
    uint32_t enter[6] = {TIDAL_KEY, TIDAL_KEY_ENTER};
    uint32_t press[6] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_PRESS, 0, 26, 5};
    uint32_t move[6] = {TIDAL_MOUSE, TIDAL_MOUSE_LEFT, TIDAL_MOUSE_MOVE, 0, 100, 100};
    uint32_t esc[6] = {TIDAL_KEY, TIDAL_KEY_ESCAPE};
    uint32_t blur[6] = {TIDAL_FOCUS};
    assert(send(&s, right, 1) == 0);
    layout(&s, 41, 16, 24);
    assert(send(&s, right, 0) == 0);
    assert(send(&s, right, 1) == 1 && s.position == 5250);
    layout(&s, 41, 21, 19);
    for (int i = 0; i < 3; ++i) {
        assert(send(&s, press, 0) == 1 && s.dragging);
        assert(send(&s, move, 0) == 1 && s.position == 7000);
        layout(&s, 41, 28, 12);
        if (i == 0) assert(send(&s, esc, 0) == 1);
        if (i == 1) assert(send(&s, blur, 0) == 0);
        if (i == 2) layout(&s, 20, 0, 20);
        assert(!s.dragging && s.position == 5250);
        layout(&s, 41, 21, 19);
    }
    assert(send(&s, enter, 1) == 1 && s.position == 0);
    layout(&s, 41, 16, 24);
    tidal_split copy = s;
    tidal_rect region = {8192, 0, 1, 1};
    tidal_rect out[3] = {{1,2,3,4}, {5,6,7,8}, {9,10,11,12}};
    assert(!tidal_split_layout(&s, &region, 0, 1, 1, 50, 0, out));
    assert(out[0].x == 1 && out[2].h == 12);
    assert(send(&s, enter, 2) == UINT32_MAX);
    assert(tidal_split_event(&s, NULL, 0) == UINT32_MAX);
    assert(memcmp(&s, &copy, sizeof s) == 0);
    puts("PASS C split layout and input");
    return 0;
}
