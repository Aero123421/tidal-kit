#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <tidal.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Document parity failed at line %d: %s\n", __LINE__, #expr); \
    exit(EXIT_FAILURE); \
} } while (0)

static void record(const uint8_t *bytes, uint32_t n) {
    CHECK(bytes && fwrite(bytes, 1, n, stdout) == n && putchar(0) != EOF);
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    const uint8_t text[] = "Send now\r\nTo 海 e\u0301ast!!", query[] = "E";
    tidal_ctx *ui = tidal_create(14, 3);
    tidal_document *doc = tidal_document_create(text, sizeof text - 1, 12, TIDAL_WRAP_WORD);
    tidal_doc_row row;
    tidal_doc_range m, sel;
    CHECK(ui && doc && tidal_document_row(doc, 1, &row) == 1);
    CHECK(tidal_document_find(doc, query, 1, row.start, &m, 1) == 1);
    CHECK(tidal_document_selection(doc, m.end, m.start, &sel));
    CHECK(printf("%u,%u,%u,%u,%u", row.start, m.start, m.end, sel.start, sel.end) > 0 && putchar(0) != EOF);
    record(tidal_document_data(doc) + sel.start, sel.end - sel.start);
    const tidal_doc_span link = {13, 16, 0x00aadd, 0, TIDAL_UNDERLINE, 0x89abcdef};
    const tidal_doc_span mark = {m.start, m.end, 0xffffff, 0, TIDAL_REVERSE, 0};
    CHECK(tidal_document_set_spans(doc, &link, 1));

    const uint32_t sizes[][2] = {{12, 12}, {6, 5}};
    for (int i = 0; i < 2; ++i) {
        tidal_doc_position pos;
        tidal_doc_hit hit;
        CHECK(tidal_document_reflow(doc, sizes[i][0], TIDAL_WRAP_WORD) != UINT32_MAX);
        CHECK(tidal_document_locate(doc, row.start, &pos) == 1);
        CHECK(tidal_document_hit(doc, 4, pos.row, &hit) == 1);
        const tidal_rect pane = {1, 1, sizes[i][1], 2};
        uint32_t count = tidal_document_draw(doc, ui, &pane, pos.row, 0xffffff, 0, 0, &mark);
        CHECK(printf("%u,%u,%u,%u,%u,%u", tidal_document_rows(doc), pos.row,
                     hit.start, hit.end, hit.tag, count) > 0 && putchar(0) != EOF);
        uint8_t bytes[256];
        uint32_t n = tidal_snapshot(ui, bytes, sizeof bytes);
        CHECK(n <= sizeof bytes);
        record(bytes, n);
        n = tidal_render(ui);
        CHECK(n && n != TIDAL_RENDER_ERROR);
        record(tidal_output(ui), n);
        CHECK(tidal_document_draw(doc, ui, &pane, pos.row, 0xffffff, 0, 0, &mark) == count);
        CHECK(tidal_render(ui) == 0);
    }
    tidal_document_destroy(doc);
    tidal_destroy(ui);
    return fflush(stdout) == 0 ? 0 : 1;
}
