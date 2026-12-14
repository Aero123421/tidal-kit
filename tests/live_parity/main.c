#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <tidal.h>

static void emit(tidal_ctx *ui, uint32_t action, uint32_t plain, const char *text) {
    const uint32_t n = tidal_render_live(ui, action, plain, text, (uint32_t)strlen(text));
    const uint8_t *data = tidal_output(ui);
    if (n == TIDAL_RENDER_ERROR || (n && (!data || fwrite(data, 1, n, stdout) != n)) || putchar(0) == EOF)
        exit(EXIT_FAILURE);
}

int main(void) {
#ifdef _WIN32
    if (_setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
#endif
    tidal_ctx *ui = tidal_create(12, 3);
    if (!ui) return 1;
    const uint32_t fg = 0x77ffcc, bg = 0x101520;
    const char title[] = "海 e\u0301", message[] = "✓\x1b[2J\n名", done[] = "完了";
    tidal_text(ui, 0, 0, 12, title, sizeof title - 1, fg, bg, 0);
    emit(ui, TIDAL_LIVE_UPDATE, 0, "");
    emit(ui, TIDAL_LIVE_UPDATE, 0, "");
    emit(ui, TIDAL_LIVE_LOG, 0, message);

    tidal_text(ui, 1, 2, 11, "15%", 3, fg, bg, 0);
    emit(ui, TIDAL_LIVE_UPDATE, 1, "");
    emit(ui, TIDAL_LIVE_CLEAR, 1, "");
    emit(ui, TIDAL_LIVE_LOG, 1, message);
    emit(ui, TIDAL_LIVE_FINISH, 1, "");
    emit(ui, TIDAL_LIVE_UPDATE, 0, "");

    if (!tidal_resize(ui, 8, 1)) return 1;
    tidal_text(ui, 0, 0, 8, done, sizeof done - 1, fg, bg, 0);
    emit(ui, TIDAL_LIVE_UPDATE, 0, "");
    emit(ui, TIDAL_LIVE_CLEAR, 0, "");
    emit(ui, TIDAL_LIVE_CLEAR, 0, "");
    emit(ui, TIDAL_LIVE_FINISH, 0, "");
    emit(ui, TIDAL_LIVE_CLEAR, 0, "");
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
