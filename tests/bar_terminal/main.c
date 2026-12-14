#include <assert.h>
#include <stdio.h>
#include <tidal_app.h>
#include <tidal_pixels.h>

typedef struct {
    tidal_pixels_ctx *pixels;
    uint32_t state;
} model;

static enum tidal_action update(void *data, enum tidal_step step, const tidal_event *e) {
    if (step != TIDAL_EVENT || e->kind != TIDAL_KEY) return TIDAL_IGNORE;
    ((model *)data)->state = e->key.cp;
    return TIDAL_REDRAW;
}

static int draw(void *data, tidal_ctx *ui, tidal_rect screen) {
    model *m = data;
    tidal_clear(ui, 0);
    const char *label = m->state == 'u' ? "保存" : "Save";
    tidal_hint items[] = {
        {"S", 1, label, (uint32_t)strlen(label), NULL, 0, 0},
        {"?", 1, "Help", 4, NULL, 0, 0},
    };
    tidal_rect area = {2, 1, screen.w - 4, 1};
    tidal_hint_bar_options opts = {.variant = TIDAL_HINT_SEGMENTED, .primary = 1, .trailing = 2, .pressed = 2};
    tidal_theme theme = TIDAL_THEME_DEFAULT;
    tidal_hint_placement slots[2];
    tidal_hint_bar_layout bar;
    assert(tidal_hint_bar(ui, &area, items, 2, &opts, &theme, slots, &bar) == 2);
    assert(bar.background == theme.selected);
    assert(slots[1].bounds.x + slots[1].bounds.w == area.w);
    area.h = bar.frame.h;
    tidal_overlay_metrics size;
    assert(tidal_overlay_size(ui, &area, &size));
    assert(tidal_pixels_resize(m->pixels, size.width, size.height));
    tidal_rect pixels = {0, 0, size.width, size.height};
    uint32_t count = tidal_pixels_hint_bar(m->pixels, &pixels, size.cell_w, size.cell_h,
                                           items, 2, &opts, &theme, NULL, NULL, NULL);
    if (m->state == 'u') {
        assert(count == TIDAL_PIXELS_USE_CELLS);
    } else {
        assert(count == 2);
        assert(tidal_overlay_rgb(ui, &area, tidal_pixels_data(m->pixels),
                                 3 * size.width * size.height, size.width, size.height, bar.background));
    }
    uint8_t text[8192];
    uint32_t n = tidal_snapshot(ui, text, sizeof text);
    assert(n && n < sizeof text);
    text[n] = 0;
    assert(strstr((char *)text, label));
    if (m->state == 'm') tidal_text(ui, 24, 1, 4, "Menu", 4, 0xffffff, 0, 0);
    return 1;
}

int main(void) {
    model m = {tidal_pixels_create(1, 1), 0};
    tidal_program program = {.draw = draw, .update = update, .images = TIDAL_IMAGES_KITTY};
    const char *error = tidal_run(&program, &m);
    tidal_pixels_destroy(m.pixels);
    if (error) fprintf(stderr, "%s\n", error);
    return error != NULL;
}
