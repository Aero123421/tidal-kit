/* cc -std=c99 -Iinclude tests/smoke.c -Lzig-out/lib -ltidal -o smoke */
#include <tidal.h>
#include <stdio.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Failed at line %d: %s\n", __LINE__, #expr); \
    status = 1; goto done; \
} } while (0)

int main(void) {
    tidal_ctx *ui = NULL;
    char *scratch = NULL;
    int status = 0;
    uint32_t n;
    const uint8_t *data;
    const char title[] = "A\xe6\xb5\xb7"; /* A + U+6D77 */
    CHECK(tidal_version() == TIDAL_ABI_VERSION);
    scratch = (char *)tidal_alloc(4);
    CHECK(scratch);
    memcpy(scratch, title, 4);
    CHECK(tidal_width(scratch, 4) == 3);
    ui = tidal_create(40, 8);
    CHECK(ui);
    tidal_clear(ui, 0x101118);
    tidal_panel(ui, 0, 0, 40, 8, 0x8090cc, 0x101118);
    tidal_fill(ui, 2, 2, 30, 1, '.', 0xabcdef, 0x101118, TIDAL_DIM);
    CHECK(tidal_text(ui, 2, 1, 30, scratch, 4, 0xffffff, 0x101118,
                     TIDAL_BOLD | TIDAL_ITALIC) == 3);
    tidal_line(ui, 4, 12, 68, 19, 0xff9988);
    tidal_progress(ui, 2, 6, 35, 750, 0x55ddff, 0x101118);
    {
        const uint32_t size = tidal_snapshot(ui, NULL, 0);
        uint8_t plain[2048];
        CHECK(size > 0 && size < sizeof plain);
        CHECK(tidal_snapshot(ui, plain, sizeof plain) == size);
        plain[size] = 0;
        CHECK(strstr((const char *)plain, title) != NULL);
    }
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
    data = tidal_output(ui);
    CHECK(data && memchr(data, 'A', n));
    CHECK(tidal_render(ui) == 0);
    tidal_invalidate(ui);
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
    CHECK(tidal_resize(ui, 8193, 1) == 0);
    CHECK(tidal_resize(ui, 20, 4) == 1);
    n = tidal_render(ui);
    CHECK(n != 0 && n != TIDAL_RENDER_ERROR);
done:
    if (ui) tidal_destroy(ui);
    if (scratch) tidal_free(scratch, 4);
    return status;
}
