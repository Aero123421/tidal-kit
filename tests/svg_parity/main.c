#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal.h>

static void emit(const uint8_t *bytes, uint32_t n) {
    if (!bytes || !n || n == TIDAL_RENDER_ERROR || fwrite(bytes, 1, n, stdout) != n || putchar(0) == EOF)
        exit(EXIT_FAILURE);
}

static void svg(tidal_ctx *ui, uint32_t dots) {
    uint32_t n = tidal_snapshot_svg(ui, dots, NULL, 0);
    if (!n || n == TIDAL_RENDER_ERROR) exit(EXIT_FAILURE);
    uint8_t *data = (uint8_t *)malloc(n);
    if (!data) exit(EXIT_FAILURE);
    /* An undersized destination must remain untouched. */
    memset(data, 0xa5, n);
    if (tidal_snapshot_svg(ui, dots, data, n - 1) != n) exit(EXIT_FAILURE);
    for (uint32_t i = 0; i < n; ++i)
        if (data[i] != 0xa5) exit(EXIT_FAILURE);
    if (tidal_snapshot_svg(ui, dots, data, n) != n) exit(EXIT_FAILURE);
    emit(data, n);
    free(data);
}

int main(void) {
#ifdef _WIN32
    if (_setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
#endif
    tidal_ctx *ui = tidal_create(10, 2);
    if (!ui) return 1;
    const uint32_t fg = 0x69e1e5, bg = 0x111827;
    const char title[] = "<&>e\u0301海👩‍💻", bar[] = "██▌⢁";
    tidal_text(ui, 1, 0, 9, title, sizeof title - 1, fg, bg, TIDAL_BOLD | TIDAL_ITALIC | TIDAL_UNDERLINE);
    if (tidal_render(ui) == TIDAL_RENDER_ERROR) return 1;
    tidal_text(ui, 1, 1, 9, bar, sizeof bar - 1, fg, bg, 0);
    svg(ui, 0);
    svg(ui, 1);
    uint32_t n = tidal_render(ui);
    emit(tidal_output(ui), n);
    if (!tidal_set_mode(ui, 1)) return 1;
    svg(ui, 1);
    if (!tidal_set_mode(ui, 2)) return 1;
    svg(ui, 1);
    n = tidal_render(ui);
    emit(tidal_output(ui), n);
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
