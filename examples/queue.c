/* Print-room simulation. Nothing is sent to a printer. See docs/C.md. */
#include <tidal_app.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

static const struct { const char *name, *stock; unsigned pages; } jobs[] = {
    {"Night bus maps", "A3 recycled", 24},
    {"Gallery guide", "A5 silk", 96},
    {"Station posters", "A2 matte", 12},
    {"Concert tickets", "A6 card", 480},
    {"Tokyo / 東京", "A4 gloss", 36},
    {"Workshop cards", "A6 recycled", 80},
};
enum { JOBS = sizeof jobs / sizeof *jobs };
enum { LIST = 1, CANCEL, APPLY };
typedef struct {
    tidal_picker *picker;
    tidal_focus *focus;
    int released[JOBS];
    int modal, small, pasting, inactive;
} Queue;

static int label(tidal_ctx *ctx, tidal_rect box, const char *text) {
    return tidal_label(ctx, &box, text, (uint32_t)strlen(text), TIDAL_LEFT, NULL);
}

static uint32_t button_state(uint32_t id, uint32_t focus, uint32_t pressed) {
    if (pressed == id) return TIDAL_BUTTON_PRESSED;
    return focus == id ? TIDAL_BUTTON_FOCUSED : TIDAL_BUTTON_NORMAL;
}

/* Resizing can retire the hit map before the picker receives paste-end.
 * Finish the interrupted edit on its original owner, without committing it. */
static int cancel_paste(Queue *q) {
    tidal_event blur = tidal_event_from_fields(TIDAL_FOCUS, 0, 0, 0, 0, 0);
    tidal_event end = tidal_event_from_fields(TIDAL_PASTE_END, 0, 0, 0, 0, 0);
    q->pasting = 0;
    return tidal_picker_event(q->picker, blur.words) != UINT32_MAX &&
           tidal_picker_event(q->picker, end.words) == TIDAL_PICK_REJECTED;
}

/* Use the same rectangles for routing and painting. At 32 x 12 each
 * stacked panel still has three interior rows. */
static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    Queue *q = model;
    tidal_clear(ctx, 0x0b0e18);
    q->small = screen.w < 32 || screen.h < 12;
    if (q->small) {
        /* Drop any held button and orphan the remaining paste bytes. */
        if (q->pasting && !cancel_paste(q)) return 0;
        if (!tidal_focus_sync(q->focus, ctx, NULL, 0, q->modal)) return 0;
        return label(ctx, screen, "Resize to 32 x 12 or Esc to quit");
    }

    char title[80], line[100];
    unsigned held = JOBS;
    for (unsigned i = 0; i < JOBS; ++i) held -= q->released[i];
    snprintf(title, sizeof title, "PRINT ROOM   %u held   %u ready", held, JOBS - held);
    const tidal_track rows[] = {{TIDAL_FIXED, 1}, {TIDAL_FLEX, 1}, {TIDAL_FIXED, 1}};
    const tidal_track halves[] = {{TIDAL_FLEX, 1}, {TIDAL_FLEX, 1}};
    tidal_rect bands[3], panels[2], list, detail;
    unsigned axis = screen.w >= 64 ? TIDAL_COLUMNS : TIDAL_ROWS;
    if (!tidal_layout_split(ctx, &screen, TIDAL_ROWS, 0, rows, 3, bands) ||
        !tidal_layout_split(ctx, &bands[1], axis, 0, halves, 2, panels) ||
        !label(ctx, bands[0], title) ||
        !tidal_panel_title(ctx, &panels[0], "Jobs", 4, NULL, &list) ||
        !tidal_panel_title(ctx, &panels[1], "Ticket", 6, NULL, &detail)) return 0;

    uint32_t selected = tidal_picker_selected(q->picker);
    const char *action = "Release";
    if (selected) {
        unsigned i = selected - 1;
        if (q->released[i]) action = "Hold";
        snprintf(line, sizeof line, "%u sheets  /  %s", jobs[i].pages, jobs[i].stock);
        if (!label(ctx, detail, jobs[i].name)) return 0;
        ++detail.y;
        if (!label(ctx, detail, line)) return 0;
        ++detail.y;
        if (!label(ctx, detail, q->released[i] ? "Ready for print" : "On hold")) return 0;
    } else if (!label(ctx, detail, "No matching jobs")) return 0;

    /* Cancel comes first, so an extra Enter never releases a job. */
    uint32_t w = screen.w < 40 ? screen.w : 40;
    tidal_rect box = {(screen.w - w) / 2, (screen.h - 5) / 2, w, 5};
    tidal_rect buttons = {box.x + 1, box.y + 3, w - 2, 1}, pair[2];
    if (!tidal_layout_split(ctx, &buttons, TIDAL_COLUMNS, 1, halves, 2, pair)) return 0;
    uint32_t flags = TIDAL_FOCUS_MODAL | TIDAL_FOCUS_CAPTURE;
    tidal_focus_region controls[] = {{LIST, list, 0}, {CANCEL, pair[0], flags}, {APPLY, pair[1], flags}};
    if (!tidal_focus_sync(q->focus, ctx, controls, q->modal ? 3 : 1, q->modal)) return 0;
    /* Keep the focus ID for restoration, but hide its cue while inactive. */
    uint32_t focus = q->inactive ? 0 : tidal_focus_current(q->focus);
    if (!tidal_picker_draw(q->picker, ctx, &list, focus == LIST, NULL)) return 0;
    if (!q->modal)
        return label(ctx, bands[2], screen.w < 44 ? "Enter review  Esc clear/quit" :
                     "Type to filter  Enter review  Esc clear/quit");

    tidal_rect inside;
    snprintf(title, sizeof title, "%s job?", action);
    uint32_t pressed = q->inactive ? 0 : tidal_focus_pressed(q->focus);
    /* Dim the fresh list without losing the job names. Keep the held
     * caption in place even when its text has no upper-case form. */
    return selected && tidal_restyle(ctx, &bands[1], 0x0b0e18, 0x0b0e18, 80, 0, 0) &&
           tidal_panel_title(ctx, &box, title, (uint32_t)strlen(title), NULL, &inside) &&
           label(ctx, inside, jobs[selected - 1].name) &&
           tidal_button_ex(ctx, &pair[0], "Cancel", 6, button_state(CANCEL, focus, pressed), NULL) &&
           tidal_button_ex(ctx, &pair[1], action, (uint32_t)strlen(action), button_state(APPLY, focus, pressed), NULL) &&
           label(ctx, bands[2], pressed ? "Drag away to cancel" : "Tab move  Enter choose  Esc back");
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    Queue *q = model;
    if (step != TIDAL_EVENT) return TIDAL_IGNORE;
    if (e->kind == TIDAL_FOCUS) q->inactive = !e->focused;
    else if (q->inactive) return TIDAL_IGNORE;
    int escape = e->kind == TIDAL_KEY && e->key.code == TIDAL_KEY_ESCAPE;
    if (q->small) return escape ? TIDAL_QUIT : TIDAL_IGNORE;
    tidal_focus_result r;
    if (!tidal_focus_event(q->focus, e->words, &r)) return TIDAL_FAIL;
    if (e->kind == TIDAL_FOCUS) {
        if (q->inactive && q->pasting)
            return cancel_paste(q) ? TIDAL_REDRAW : TIDAL_FAIL;
        /* A missed release must not leave the list dragging on focus-in. */
        if (q->inactive && tidal_picker_event(q->picker, e->words) == UINT32_MAX)
            return TIDAL_FAIL;
        return TIDAL_REDRAW;
    }
    /* A second event can arrive before draw registers the next layer. */
    if (!r.focused) return TIDAL_IGNORE;
    if (q->modal) {
        uint32_t confirmed = tidal_focus_confirmed(q->focus);
        if (escape || confirmed == CANCEL) q->modal = 0;
        else if (confirmed == APPLY) {
            unsigned i = tidal_picker_selected(q->picker) - 1;
            const char *action = q->released[i] ? "Hold" : "Release";
            if (tidal_focus_button_caption(q->focus, APPLY, action, (uint32_t)strlen(action)) !=
                TIDAL_CAPTION_FULL) return TIDAL_IGNORE;
            q->released[i] = !q->released[i];
            q->modal = 0;
        }
        if (!q->modal) tidal_focus_invalidate(q->focus);
        return TIDAL_REDRAW;
    }
    if (r.target != LIST) return TIDAL_IGNORE;
    if (e->kind == TIDAL_PASTE_BEGIN) q->pasting = 1;
    if (e->kind == TIDAL_PASTE_END) q->pasting = 0;
    uint32_t result = tidal_picker_event(q->picker, e->words);
    if (result == UINT32_MAX) return TIDAL_FAIL;
    if (result == TIDAL_PICK_IGNORED) return TIDAL_IGNORE;
    if (result == TIDAL_PICK_CANCELLED) {
        if (!tidal_picker_query(q->picker, NULL, 0)) return TIDAL_QUIT;
        tidal_picker_reset(q->picker);
    } else if (result >= TIDAL_PICK_CHOSEN) {
        q->modal = 1;
        tidal_focus_invalidate(q->focus);
    }
    return TIDAL_REDRAW;
}

static int queue_init(Queue *q) {
    char labels[512];
    size_t used = 0;
    for (unsigned i = 0; i < JOBS; ++i) {
        size_t len = strlen(jobs[i].name) + 1;
        if (len > sizeof labels - used) return 0;
        memcpy(labels + used, jobs[i].name, len);
        used += len;
    }
    q->picker = tidal_picker_create((const uint8_t *)labels, (uint32_t)used);
    q->focus = tidal_focus_create(3);
    return q->picker && q->focus;
}

static void queue_destroy(Queue *q) {
    tidal_picker_destroy(q->picker);
    tidal_focus_destroy(q->focus);
}

#ifndef TIDAL_NO_MAIN
static int print_snapshot(const uint8_t *data, uint32_t n) {
#ifdef _WIN32
    /* A pipe takes UTF-8. A console may still be using an OEM code page.
       Write UTF-16 directly without changing a shared console setting. */
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    DWORD mode;
    if (GetConsoleMode(out, &mode)) {
        while (n) {
            WCHAR text[4096 + 2];
            uint32_t take = n < 4096 ? n : 4096;
            const uint8_t *lf = memchr(data, '\n', take);
            if (lf) take = (uint32_t)(lf - data);
            else while (take < n && take && (data[take] & 0xc0) == 0x80) --take;
            int units = take ? MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                (const char *)data, (int)take, text, 4096) : 0;
            if (!units && (take || !lf)) return 0;
            if (lf) {
                text[units++] = '\r';
                text[units++] = '\n';
                ++take;
            }
            DWORD written;
            if (!WriteConsoleW(out, text, (DWORD)units, &written, NULL) || written != (DWORD)units) return 0;
            data += take;
            n -= take;
        }
        return 1;
    }
#endif
    return fwrite(data, 1, n, stdout) == n && fflush(stdout) == 0;
}

static int snapshot(Queue *q, uint32_t w, uint32_t h) {
    tidal_ctx *ctx = tidal_create(w, h);
    if (!ctx) return 0;
    uint32_t n = draw(q, ctx, (tidal_rect){0, 0, w, h}) ? tidal_snapshot(ctx, NULL, 0) : UINT32_MAX;
    uint8_t *bytes = n == UINT32_MAX ? NULL : malloc(n);
    int ok = bytes && tidal_snapshot(ctx, bytes, n) == n && print_snapshot(bytes, n);
    free(bytes);
    tidal_destroy(ctx);
    return ok;
}

static uint32_t size_arg(const char *arg) {
    char *end;
    unsigned long n = strtoul(arg, &end, 10);
    return *arg >= '0' && *arg <= '9' && !*end && n <= 8192 ? (uint32_t)n : 0;
}

int main(int argc, char **argv) {
    const char usage[] = "usage: queue [--snapshot [width height]]";
    if (argc == 2 && (!strcmp(argv[1], "--help") || !strcmp(argv[1], "-h"))) {
        int n = printf("%s\nType to filter jobs. Enter opens a review. Tab selects a button.\n"
                       "--snapshot  Print a plain preview without opening a terminal.\n", usage);
        return n < 0 || fflush(stdout) != 0;
    }
    if (argc != 1 && !((argc == 2 || argc == 4) && !strcmp(argv[1], "--snapshot"))) {
        fprintf(stderr, "%s\n", usage);
        return 2;
    }
    Queue q = {0};
    const char *error = NULL;
    if (!queue_init(&q)) error = "Cannot create controls";
    else if (argc == 1) {
        const tidal_program app = {.draw = draw, .update = update, .mouse = 1,
                                   .flags = TIDAL_STANDALONE | TIDAL_FOCUSED_INPUT};
        error = tidal_run(&app, &q);
    } else if (!snapshot(&q, argc == 4 ? size_arg(argv[2]) : 72,
                            argc == 4 ? size_arg(argv[3]) : 14)) error = "Cannot export queue";
    queue_destroy(&q);
    if (error) fprintf(stderr, "%s\n", error);
    return error ? 1 : 0;
}
#endif
