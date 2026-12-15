#include <stdio.h>
#include <stdlib.h>
#include <tidal.h>

static void check(uint32_t ok) {
    if (ok != 1) exit(EXIT_FAILURE);
}

static void rect(tidal_rect r) {
    printf("%u,%u,%u,%u", r.x, r.y, r.w, r.h);
}

static void page(tidal_hint_guide_layout g) {
    const tidal_guide_position p[] = {g.first, g.previous, g.next, g.page_up, g.page_down, g.last};
    for (unsigned i = 0; i < 6; ++i) printf("%u,%u,", p[i].item, p[i].line);
    printf("%u,%u,%u,%u,%u", g.end, g.count, g.rows, g.total_rows, g.label_x);
    putchar(0);
}

static void snapshot(tidal_ctx *ui) {
    uint32_t n = tidal_snapshot_svg(ui, 0, NULL, 0);
    if (!n || n == TIDAL_RENDER_ERROR) exit(EXIT_FAILURE);
    uint8_t *svg = (uint8_t *)malloc(n);
    if (!svg || tidal_snapshot_svg(ui, 0, svg, n) != n || fwrite(svg, 1, n, stdout) != n)
        exit(EXIT_FAILURE);
    putchar(0);
    free(svg);
}

static void row_layout(tidal_row_layout layout) {
    rect(layout.label);
    putchar(',');
    rect(layout.meta);
    printf(",%u,%u", layout.label_cells, layout.clipped);
    putchar(0);
}

int main(void) {
    tidal_theme paper;
    check(tidal_theme_preset(TIDAL_PRESET_PAPER, &paper));
    const tidal_part_patch patch = {TIDAL_PART_TITLE, 0x123456, TIDAL_KEEP_COLOR, 128, TIDAL_ITALIC, TIDAL_BOLD};
    const tidal_system sys = {TIDAL_SPACIOUS, TIDAL_USE_THEME | TIDAL_USE_GAP, paper, 0, 4, &patch, 1};
    const uint32_t spacing[] = {3, 96}, widths[] = {79, 80, 96};
    for (unsigned i = 0; i < 2; ++i) {
        uint32_t pair[2];
        check(tidal_system_spacing(&sys, spacing[i], pair));
        printf("%u,%u", pair[0], pair[1]);
        putchar(0);
    }
    for (unsigned i = 0; i < 3; ++i) {
        tidal_rect area = {3, 2, widths[i], 8};
        tidal_workspace panes;
        const tidal_rect hidden = {0, 0, 0, 0};
        check(tidal_workspace_split(&area, &sys, NULL, &panes));
        rect(panes.list);
        putchar(',');
        rect(panes.has_detail ? panes.detail : hidden);
        putchar(0);
    }
    tidal_ctx *ui = tidal_create(40, 6);
    if (!ui) return 1;
    tidal_rect outer = {1, 0, 38, 6}, inside;
    check(tidal_workspace_panel(ui, &outer, &sys, "Files", 5, &inside));
    rect(inside);
    putchar(0);
    const tidal_heading heading = {"Docs", 4, "src/", 4, "1/2", 3, 0};
    check(tidal_workspace_heading(ui, &inside, &sys, &heading));
    const char label[] = "notes-東京テ\u3099モ-file.txt";
    const tidal_row row = {label, sizeof label - 1, "4 B", 3, TIDAL_STATE_SELECTED | TIDAL_STATE_FOCUSED, 0, 12, 9, 15};
    const tidal_rect rows[] = {{2, 2, 36, 1}, {2, 3, 13, 1}, {2, 4, 7, 1}};
    for (unsigned i = 0; i < 3; ++i) {
        tidal_row_layout layout;
        check(tidal_workspace_row(NULL, &rows[i], &sys, &row, &layout));
        row_layout(layout);
        check(tidal_workspace_row(ui, &rows[i], &sys, &row, &layout));
        row_layout(layout);
    }
    for (unsigned x = 21; x <= 22; ++x) {
        tidal_style s;
        uint32_t state = TIDAL_STATE_PRESSED | TIDAL_STATE_FOCUSED;
        if (x == 22) state |= TIDAL_STATE_DISABLED;
        check(tidal_system_style(&sys, TIDAL_PART_BUTTON, state, &s));
        check(tidal_text(ui, x, 4, 1, "B", 1, s.fg, s.bg, s.attrs));
    }
    snapshot(ui);
#define HINT(k, s) {k, sizeof(k)-1, s, sizeof(s)-1, NULL, 0, 0}
    const tidal_hint keys[] = {HINT("Ctrl+S", "Review the change"), HINT("↑↓", "次の区間を見る"),
                               HINT("Space", "Resume the current job"), HINT("?", "Show controls")};
    tidal_hint_guide_options opts = {{0, 0}, 0, 0, 1u << 2, 0};
    const tidal_rect tiny = {0, 0, 8, 2}, normal = {2, 1, 24, 4};
    tidal_hint_guide_layout g;
    check(tidal_hint_guide(NULL, &tiny, &sys, keys, 4, &opts, &g));
    page(g);
    check(tidal_hint_guide(NULL, &normal, &sys, keys, 4, &opts, &g));
    page(g);
    opts.first = g.next;
    check(tidal_hint_guide(ui, &normal, &sys, keys, 4, &opts, &g));
    page(g);
    snapshot(ui);

    check(tidal_resize(ui, 84, 7));
#define FACT(text, alt, part, rank, right, reserve) \
    {text, sizeof(text)-1, alt, sizeof(alt)-1, TIDAL_PART_##part, rank, right, reserve}
    const tidal_status_fact facts[] = {
        FACT("4 errors", "E 4", DANGER, 5, 0, 12),
        FACT("Cafe\u0301", "", TITLE, 6, 1, 0),
        FACT("6 alerts", "W 6", WARNING, 5, 0, 0),
        FACT("位置 1/4", "1/4", SECONDARY, 10, 1, 14),
        FACT("7 skipped", "", SECONDARY, 5, 0, 0),
    };
    const tidal_status_fact guard = FACT("###", "", SECONDARY, 0, 0, 0);
    tidal_status_slot slots[5];
    for (unsigned y = 1; y <= 6; y += 5) {
        const tidal_rect area = {1, y, 3, 1};
        check(tidal_workspace_status(ui, &area, &sys, &guard, 1, slots));
    }
    const uint32_t status_widths[] = {1, 20, 36, 45, 80};
    for (unsigned i = 0; i < 5; ++i) {
        const tidal_rect area = {2, i+1, status_widths[i], 2};
        for (unsigned paint = 0; paint <= 1; ++paint) {
            check(tidal_workspace_status(paint ? ui : NULL, &area, &sys, facts, 5, slots));
            for (unsigned j = 0; j < 5; ++j) {
                if (j) putchar(',');
                rect(slots[j].bounds);
                printf(",%u", slots[j].form);
            }
            putchar(0);
        }
    }
    snapshot(ui);
    tidal_destroy(ui);
    return fflush(stdout) != 0;
}
