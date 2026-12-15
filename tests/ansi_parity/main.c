#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal_app.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "ANSI parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

/* The index owns its input even after this buffer goes out of scope. */
static tidal_ansi_index *long_line(void) {
    const char blue[] = "\x1b[34m", tail[] = "tail海";
    char bytes[sizeof blue - 1 + 12288 + sizeof tail - 1];
    memcpy(bytes, blue, sizeof blue - 1);
    memset(bytes + sizeof blue - 1, 'x', 12288);
    memcpy(bytes + sizeof blue - 1 + 12288, tail, sizeof tail - 1);
    return tidal_ansi_index_create(bytes, sizeof bytes, 4);
}

static uint32_t foreground(tidal_ctx *ui, uint32_t x, uint32_t y) {
    uint32_t cell[14];
    CHECK(tidal_cell_at(ui, x, y, cell));
    return tidal_read_word(cell + 11);
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    const char overlap[] = "aba\x1b[31mba ABA";
    tidal_ansi_index *repeated = tidal_ansi_index_create(overlap, sizeof overlap - 1, 4);
    CHECK(repeated);
    uint32_t hit[2];
    CHECK(tidal_ansi_index_find(repeated, "aba", 3, hit) == 1);
    CHECK(hit[0] == 0 && hit[1] == 3);
    CHECK(tidal_ansi_index_find_ex(repeated, "aba", 3, TIDAL_SEARCH_BACKWARD, hit) == 1);
    CHECK(hit[0] == 2 && hit[1] == 5);
    CHECK(tidal_ansi_index_find_ex(repeated, "aba", 3, TIDAL_SEARCH_BACKWARD | TIDAL_SEARCH_IGNORE_CASE, hit) == 1);
    CHECK(hit[0] == 6 && hit[1] == 9);
    tidal_ansi_index_destroy(repeated);
    const char bytes[] = "!\t\x1b]0;hidden\x07\x1b[31mX\0E\x1b[32mRR\x1b[0mOR海 details\nskip";
    const char query[] = "error海";
    tidal_ansi_index *line = tidal_ansi_index_create(bytes, sizeof bytes - 1, 4);
    tidal_ansi_index *large = long_line();
    CHECK(line && large);
    uint32_t width = tidal_ansi_index_width(line), total = tidal_ansi_index_width(large);
    CHECK(width == 20 && total == 12294);
    CHECK(tidal_ansi_index_find(line, query, sizeof query - 1, hit) == 1);
    CHECK(tidal_ansi_index_find(line, "hidden", 6, hit) == 0);
    CHECK(tidal_ansi_index_find(line, "skip", 4, hit) == 0);
    CHECK(hit[0] == 5 && hit[1] == 12);

    tidal_ctx *ui = tidal_create(14, 2);
    CHECK(ui);
    const uint32_t mark[] = {hit[0], hit[1], 0x123456, 0xabcdef, TIDAL_BOLD};
    uint32_t first = tidal_ansi_index_draw(ui, line, 0, 0, 14, 0xffffff, 0, 0, 0,
                                           TIDAL_ANSI_ALL, 1, mark);
    uint32_t last = tidal_ansi_index_draw(ui, large, 0, 1, 14, 0xffffff, 0, 0, total - 14,
                                          TIDAL_ANSI_FOREGROUND, 0, NULL);
    CHECK(first == 14 && last == 14);
    const uint32_t columns[] = {5, 7, 10};
    for (size_t i = 0; i < sizeof columns / sizeof columns[0]; ++i) {
        uint32_t cell[14];
        CHECK(tidal_cell_at(ui, columns[i], 0, cell));
        CHECK(tidal_read_word(cell + 11) == mark[2] && tidal_read_word(cell + 12) == mark[3]);
        CHECK(tidal_read_word(cell + 13) == mark[4]);
    }
    printf("%u|%u|%u|%u|%u|%u|%u|%u|%u\n", width, hit[0], hit[1], first, total, last,
           foreground(ui, 4, 0), foreground(ui, 7, 0), foreground(ui, 0, 1));
    uint8_t snapshot[128];
    uint32_t n = tidal_snapshot(ui, snapshot, sizeof snapshot);
    CHECK(n && n <= sizeof snapshot);
    fwrite(snapshot, 1, n, stdout);
    putchar('\n');
    putchar(0);
    tidal_destroy(ui);
    tidal_ansi_index_destroy(large);
    tidal_ansi_index_destroy(line);
    return ferror(stdout) || fflush(stdout);
}
