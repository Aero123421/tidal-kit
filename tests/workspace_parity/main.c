#include <stdio.h>
#include <stdlib.h>
#include <tidal.h>

static void check(uint32_t ok) {
    if (ok != 1) exit(EXIT_FAILURE);
}

static void rect(tidal_rect r) {
    printf("%u,%u,%u,%u", r.x, r.y, r.w, r.h);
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
    uint32_t n = tidal_snapshot_svg(ui, 0, NULL, 0);
    if (!n || n == TIDAL_RENDER_ERROR) return 1;
    uint8_t *svg = (uint8_t *)malloc(n);
    if (!svg || tidal_snapshot_svg(ui, 0, svg, n) != n || fwrite(svg, 1, n, stdout) != n) return 1;
    putchar(0);
    free(svg);
    tidal_destroy(ui);
    return fflush(stdout) != 0;
}
