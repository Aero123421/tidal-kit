#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Screen parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

typedef struct { int json, confirmed; } Choice;

static int draw(void *model, tidal_ctx *ctx, tidal_rect area) {
    const Choice *choice = (const Choice *)model;
    const char *menu = choice->json ? " CSV   *JSON" : "*CSV    JSON";
    const char *file = choice->json ? "東京.json" : "東京.csv";
    char line[32];
    int n = snprintf(line, sizeof line, "%s%s", choice->confirmed ? "Use " : "", file);
    tidal_clear(ctx, 0);
    return n > 0 && (size_t)n < sizeof line &&
           tidal_text(ctx, 0, 0, area.w, menu, (uint32_t)strlen(menu), 0xffffff, 0, 0) &&
           tidal_text(ctx, 0, 1, area.w, line, (uint32_t)n, 0xffffff, 0, 0);
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    Choice *choice = (Choice *)model;
    if (step != TIDAL_EVENT) return TIDAL_IGNORE;
    if (e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_RIGHT) choice->json = 1;
    else if (e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_ENTER) choice->confirmed = 1;
    else if (e->kind == TIDAL_MOUSE && e->mouse.button == TIDAL_MOUSE_LEFT &&
             e->mouse.kind == TIDAL_MOUSE_PRESS && e->mouse.x == 1 && e->mouse.y == 0)
        choice->json = 0;
    else return TIDAL_IGNORE;
    return TIDAL_REDRAW;
}

static void snapshot(tidal_test_screen *s) {
    uint8_t bytes[128];
    CHECK(tidal_test_step(s, 0));
    uint32_t n = tidal_snapshot(s->ctx, bytes, sizeof bytes);
    CHECK(n && n <= sizeof bytes);
    fwrite(bytes, 1, n, stdout);
    putchar(0);
}

static void feed(tidal_test_screen *s, const char *bytes) {
    CHECK(tidal_test_feed(s, bytes, strlen(bytes)));
}

static void run(uint32_t inline_rows) {
    Choice choice = {0, 0};
    tidal_program app;
    memset(&app, 0, sizeof app);
    app.draw = draw;
    app.update = update;
    app.flags = TIDAL_FOCUSED_INPUT;
    app.inline_rows = inline_rows;
    app.mouse = !inline_rows;

    tidal_test_screen s;
    CHECK(tidal_test_init(&s, &app, &choice, 16, 4));
    snapshot(&s);
    feed(&s, "\033[");
    feed(&s, "C");
    feed(&s, "\033[O\r\033[I");
    feed(&s, "\033[200~\r\033[201~");
    snapshot(&s);
    feed(&s, "\033[<0;2;1");
    CHECK(tidal_test_resize(&s, 14, 3));
    snapshot(&s);
    feed(&s, "M\r\n");
    feed(&s, "\033[<0;2;1m\r\n");
    snapshot(&s);
    feed(&s, "\033[<0;2;1M\033[<0;2;1m");
    snapshot(&s);
    feed(&s, "\r");
    snapshot(&s);
    feed(&s, "\003\033[C");
    CHECK(s.finished && !s.error && choice.confirmed);
    fputs(choice.json ? "JSON" : "CSV", stdout);
    putchar(0);
    tidal_test_deinit(&s);
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    run(0);
    run(2);
    return ferror(stdout) || fflush(stdout);
}
