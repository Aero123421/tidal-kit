#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdlib.h>
#include <stdio.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Diff parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    const char patch[] = "--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n";
    const tidal_rect area = {3, 1, 82, 5};
    const uint8_t *query = (const uint8_t *)"LAST";
    tidal_ctx *ui = tidal_create(85, 6);
    tidal_diff *diff = tidal_diff_create((const uint8_t *)patch, sizeof patch - 1);
    CHECK(ui && diff && tidal_diff_set_split(diff, 1));
    CHECK(tidal_diff_draw_dusk(diff, ui, &area));
    CHECK(tidal_diff_find(diff, query, 4, 0) == 1);
    CHECK(!tidal_diff_select_at(diff, 43, 3) && !tidal_diff_select_at(diff, 10, 4));
    const uint32_t key[] = {TIDAL_KEY, TIDAL_KEY_CHAR, 't', 0, 0, 0};
    uint32_t words[6];
    for (int j = 0; j < 6; ++j) words[j] = tidal_read_word(&key[j]);
    for (int i = 0; i < 5; ++i) {
        if (i < 2) CHECK(tidal_diff_select_at(diff, i == 0 ? 10 : 65, 3));
        else if (i < 4) CHECK(tidal_diff_event(diff, words) == 1);
        else CHECK(tidal_diff_find(diff, query, 4, 0) == 1);
        CHECK(tidal_diff_draw_dusk(diff, ui, &area));
        tidal_diff_info info;
        tidal_diff_row row;
        CHECK(tidal_diff_get_info(diff, &info) && tidal_diff_get_row(diff, info.selected, &row));
        CHECK(tidal_diff_paired_row(diff) == (i < 4 ? 5 - info.selected : 0));
        CHECK(row.kind == TIDAL_DIFF_REMOVED || row.kind == TIDAL_DIFF_ADDED);
        printf("%u|%u|%s|%u|%u|", info.selected - 1, row.hunk - 1,
               row.kind == TIDAL_DIFF_ADDED ? "added" : "removed", row.old_line, row.new_line);
        fwrite(row.path, 1, row.path_len, stdout);
        putchar('|');
        fwrite(row.text, 1, row.text_len, stdout);
        putchar(0);
        uint8_t bytes[2048];
        uint32_t n = tidal_snapshot(ui, bytes, sizeof bytes);
        CHECK(n <= sizeof bytes);
        fwrite(bytes, 1, n, stdout);
        putchar(0);
        n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR);
        fwrite(tidal_output(ui), 1, n, stdout);
        putchar(0);
    }
    tidal_diff_destroy(diff);
    tidal_destroy(ui);
    return ferror(stdout) || fflush(stdout);
}
