#include <tidal_app.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

typedef struct { uint64_t count; } Counter;

static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    const Counter *c = model;
    const uint32_t bg = 0x0b0e18;
    char line[32];
    int n = snprintf(line, sizeof line, "Count   %" PRIu64, c->count);
    if (n < 0 || (size_t)n >= sizeof line) return 0;
    if (tidal_width(line, (uint32_t)n) > screen.w)
        n = snprintf(line, sizeof line, "%" PRIu64, c->count);
    if (n < 0 || (size_t)n >= sizeof line) return 0;
    tidal_clear(ctx, bg);
    const char *value = tidal_width(line, (uint32_t)n) <= screen.w ? line : "…";
    tidal_text(ctx, 0, 0, screen.w, value, (uint32_t)strlen(value), 0x69e1e5, bg, TIDAL_BOLD);
    if (screen.h > 1) {
        static const char *const hints[] = {
            "Enter / click  +1       Esc  quit", "Enter +1 Esc", "Enter Esc", "Esc"
        };
        for (size_t i = 0; i < sizeof hints / sizeof hints[0]; ++i) {
            uint32_t len = (uint32_t)strlen(hints[i]);
            if (tidal_width(hints[i], len) > screen.w) continue;
            tidal_text(ctx, 0, 1, screen.w, hints[i], len, 0xf2f1fc, bg, 0);
            break;
        }
    }
    return 1;
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    Counter *c = model;
    if (step != TIDAL_EVENT) return TIDAL_IGNORE;
    if (e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_ESCAPE) return TIDAL_QUIT;
    if ((e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_ENTER) ||
        (e->kind == TIDAL_MOUSE && e->mouse.button == TIDAL_MOUSE_LEFT &&
         e->mouse.kind == TIDAL_MOUSE_PRESS)) {
        if (c->count < UINT64_MAX) ++c->count;
        return TIDAL_REDRAW;
    }
    return TIDAL_IGNORE;
}

static const tidal_program app = {.draw = draw, .update = update, .mouse = 1, .flags = TIDAL_STANDALONE};

#ifndef TIDAL_NO_MAIN
static int snapshot(Counter *c) {
    const tidal_rect screen = {0, 0, 36, 2};
    tidal_ctx *ctx = tidal_create(screen.w, screen.h);
    if (!ctx) return 0;
    uint8_t text[256];
    uint32_t n = draw(c, ctx, screen) ? tidal_snapshot(ctx, text, sizeof text) : 0;
    tidal_destroy(ctx);
    return n && n <= sizeof text && fwrite(text, 1, n, stdout) == n && fflush(stdout) == 0;
}

int main(int argc, char **argv) {
    const char usage[] = "usage: counter [--snapshot]";
    Counter c = {0};
    const char *error;
    if (argc == 1) error = tidal_run(&app, &c);
    else if (argc == 2 && !strcmp(argv[1], "--snapshot"))
        error = snapshot(&c) ? NULL : "Cannot export counter";
    else if (argc == 2 && (!strcmp(argv[1], "--help") || !strcmp(argv[1], "-h"))) {
        int n = printf("%s\nPress Enter or click to count. Esc quits.\n"
                       "--snapshot  Print a plain preview without opening a terminal.\n", usage);
        error = n >= 0 && fflush(stdout) == 0 ? NULL : "Cannot print help";
    } else error = usage;
    if (error) fprintf(stderr, "%s\n", error);
    return error != NULL;
}
#endif
