/* C11 smoke test. Run standalone or pass an RGB24 reference file as argv[1]. */
#include <tidal_pixels.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Pixel ABI check failed at line %d: %s\n", __LINE__, #expr); \
    status = 1; goto done; \
} } while (0)

enum { width = 320, height = 180, bytes = width * height * 3 };

static int compare_rgb(const char *path, const uint8_t *data) {
    FILE *ref = fopen(path, "rb");
    if (!ref) {
        perror(path);
        return 0;
    }
    for (size_t i = 0; i < bytes; i++) {
        int expected = fgetc(ref);
        if (expected != data[i]) {
            fprintf(stderr, "RGB difference at byte %zu: C %u, reference %d\n",
                    i, (unsigned)data[i], expected);
            fclose(ref);
            return 0;
        }
    }
    int ok = fgetc(ref) == EOF && !ferror(ref);
    fclose(ref);
    return ok;
}

static unsigned rgb(tidal_pixels_ctx *p, unsigned x, unsigned y) {
    const uint8_t *v = tidal_pixels_data(p) + 3 * (y * tidal_pixels_width(p) + x);
    return ((unsigned)v[0] << 16) | (v[1] << 8) | v[2];
}

static int check_paths(void) {
    int status = 0;
    tidal_pixels_ctx *p = NULL;
    tidal_pixels_path *path = NULL;
    tidal_path_command cmds[] = {
        {TIDAL_PATH_MOVE, 3, 3, NAN, 0, 0, 0}, /* Unused coordinates are ignored. */
        {TIDAL_PATH_LINE, 17, 3, 0, 0, 0, 0},
        {TIDAL_PATH_QUADRATIC, 23, 4, 19, 13, 0, 0},
        {TIDAL_PATH_CUBIC, 17, 18, 2, 19, 3, 3},
        {TIDAL_PATH_CLOSE, 0, 0, 0, 0, 0, 0},
        {TIDAL_PATH_MOVE, 7, 7, 0, 0, 0, 0},
        {TIDAL_PATH_LINE, 11, 7, 0, 0, 0, 0},
        {TIDAL_PATH_LINE, 11, 10, 0, 0, 0, 0},
        {TIDAL_PATH_LINE, 7, 10, 0, 0, 0, 0},
        {TIDAL_PATH_CLOSE, 0, 0, 0, 0, 0, 0}
    };
    const tidal_transform m = {1.5f, 0, 0, 1.25f, 4, 2};
    const tidal_transform turn = {0, 1, -1, 0, 24, 2};
    const tidal_transform huge = {1000000, 0, 0, 1, 0, 0};
    tidal_path_command limit[1025];
    uint8_t before[48 * 32 * 3];
    unsigned edge;

    /* Bound the input commands and flattened vertex count independently. */
    limit[0] = cmds[0];
    for (unsigned i = 1; i < 1025; i++) limit[i] = cmds[i % 2 ? 1 : 6];
    CHECK(!tidal_pixels_path_create(limit, 1025, 0.125f));
    path = tidal_pixels_path_create(limit, 1024, 0.001f);
    CHECK(path);
    tidal_pixels_path_destroy(path);
    path = NULL;
    limit[2] = cmds[2];
    CHECK(!tidal_pixels_path_create(limit, 1024, 0.125f));
    limit[1] = cmds[4]; /* CLOSE followed by a segment without a new MOVE. */
    CHECK(!tidal_pixels_path_create(limit, 3, 0.125f));
    CHECK(!tidal_pixels_path_create(cmds + 1, 1, 0.125f));
    CHECK(!tidal_pixels_path_create(cmds, 0, 0.125f));
    CHECK(!tidal_pixels_path_create(cmds, 10, NAN));
    CHECK(!tidal_pixels_path_create(cmds, 10, 0.0009f));
    CHECK(!tidal_pixels_path_create(cmds, 10, 4097));
    limit[1].kind = 99;
    CHECK(!tidal_pixels_path_create(limit, 2, 0.125f));
    limit[0].x1 = NAN;
    CHECK(!tidal_pixels_path_create(limit, 1, 0.125f));

    /* Three corners form a triangle for fills but only two edges for strokes. */
    path = tidal_pixels_path_create(cmds + 5, 3, 4096);
    CHECK(path);
    CHECK(tidal_pixels_path_contains(path, NULL, TIDAL_EVEN_ODD, 10, 8) == 1);
    CHECK(tidal_pixels_path_contains_stroke(path, NULL, 1, 9, 8.5f) == 0);
    CHECK(tidal_pixels_path_contains_stroke(path, NULL, 2, 6.25f, 7) == 1);
    tidal_pixels_path_destroy(path);

    path = tidal_pixels_path_create(cmds, 10, 0.125f);
    CHECK(path);
    memset(cmds, 0, sizeof(cmds));
    CHECK(tidal_pixels_path_contains(path, &m, TIDAL_EVEN_ODD, 17, 12) == 0);
    CHECK(tidal_pixels_path_contains(path, &m, TIDAL_NON_ZERO, 17, 12) == 1);
    CHECK(tidal_pixels_path_contains(path, &turn, TIDAL_NON_ZERO, 16, 11) == 1);
    CHECK(tidal_pixels_path_contains(path, &turn, TIDAL_EVEN_ODD, 16, 11) == 0);
    CHECK(tidal_pixels_path_contains_stroke(path, &m, 1.75f, 9, 6) == 1);
    CHECK(tidal_pixels_path_contains_stroke(path, &m, 1.75f, 14, 4.75f) == 0);
    CHECK(tidal_pixels_path_contains(path, &m, 2, 17, 12) == -1);
    CHECK(tidal_pixels_path_contains(path, &huge, TIDAL_NON_ZERO, 0, 0) == -1);
    CHECK(tidal_pixels_path_contains_stroke(path, NULL, 1, NAN, 0) == -1);
    CHECK(tidal_pixels_path_contains_stroke(path, NULL, 16385, 0, 0) == -1);

    p = tidal_pixels_create(48, 32);
    CHECK(p && tidal_pixels_clear(p, 0x172330));
    CHECK(tidal_pixels_fill_path(p, path, &m, TIDAL_EVEN_ODD, 0x64ced3, 178) == 1);
    edge = rgb(p, 13, 5);
    CHECK(tidal_pixels_stroke_path(p, path, &m, 1.75f, 0xffdf97, 211) == 1);
    CHECK(rgb(p, 17, 12) == 0x172330 && rgb(p, 13, 5) != edge);
    CHECK(tidal_pixels_pixel(p, 0, 0, 0x64ced3, 178));
    CHECK(rgb(p, 13, 8) == rgb(p, 0, 0));
    memcpy(before, tidal_pixels_data(p), sizeof(before));
    CHECK(tidal_pixels_fill_path(p, path, NULL, 2, 0, 255) == 0);
    CHECK(tidal_pixels_fill_path(p, path, &huge, TIDAL_NON_ZERO, 0, 255) == 0);
    CHECK(tidal_pixels_stroke_path(p, path, NULL, 0, 0, 255) == 0);
    CHECK(tidal_pixels_stroke_path(p, path, NULL, 1, 0, 256) == 0);
    CHECK(!memcmp(before, tidal_pixels_data(p), sizeof(before)));
    CHECK(tidal_pixels_push_clip(p, 17, 12, 1, 1));
    CHECK(tidal_pixels_fill_path(p, path, &m, TIDAL_NON_ZERO, 0xabcdef, 255));
    CHECK(tidal_pixels_pop_clip(p));
    CHECK(rgb(p, 17, 12) == 0xabcdef);
    memcpy(before + 3 * (12 * 48 + 17), "\xab\xcd\xef", 3);
    CHECK(!memcmp(before, tidal_pixels_data(p), sizeof(before)));
    tidal_pixels_destroy(p);
    p = tidal_pixels_create(24, 24);
    CHECK(p && tidal_pixels_fill_path(p, path, NULL, TIDAL_NON_ZERO, 0x123456, 255));
    CHECK(rgb(p, 9, 8) == 0x123456 && rgb(p, 0, 0) == 0);
done:
    if (p) tidal_pixels_destroy(p);
    if (path) tidal_pixels_path_destroy(path);
    return status;
}

int main(int argc, char **argv) {
    tidal_pixels_ctx *p = NULL;
    int status = 0;
    const char title[] = "Tidal Kit";
    const uint8_t mask[] = {0, 255, 128, 255, 128, 0};
    const uint8_t first_row[] = {0, 0, 0, 255, 0, 0, 128, 0, 0};
    const uint8_t *frame;
    uint8_t *input;
    float advance;

    CHECK(argc == 1 || argc == 2);
    CHECK(tidal_pixels_version() == TIDAL_PIXELS_ABI_VERSION);
    CHECK(check_paths() == 0);
    CHECK(!tidal_pixels_create(0, 1));
    p = tidal_pixels_create(width, height);
    CHECK(p && tidal_pixels_width(p) == width && tidal_pixels_height(p) == height);
    CHECK(!tidal_pixels_mask(p, mask, sizeof(mask) - 1, 3, 2, 0, 0, 0xff0000, 255));
    CHECK(tidal_pixels_mask(p, mask, sizeof(mask), 3, 2, 0, 0, 0xff0000, 255));
    frame = tidal_pixels_data(p);
    CHECK(frame && memcmp(frame, first_row, sizeof(first_row)) == 0);
    CHECK(!tidal_pixels_resize(p, 8193, 2));
    CHECK(frame == tidal_pixels_data(p) && memcmp(frame, first_row, sizeof(first_row)) == 0);

    /* Render the same complete scene as pixel_smoke.sh. */
    CHECK(tidal_pixels_clear(p, 0x131629));
    CHECK(tidal_pixels_gradient(p, 0, 0, width, height, 0, 0x131725, 0x283655, 255));
    CHECK(tidal_pixels_glow(p, 95, 54, 95, 0x6c49f2, 225));
    CHECK(tidal_pixels_circle(p, 180, 85, 56, 0x49f2aa, 176));
    CHECK(tidal_pixels_shadow(p, 32, 38, 256, 116, 18, 16, 0, 110));
    CHECK(tidal_pixels_glass(p, 32, 32, 256, 116, 18, 12, 0x13172d, 140));
    CHECK(tidal_pixels_border(p, 32, 32, 256, 116, 18, 1, 0xffffff, 100));
    CHECK(tidal_pixels_push_clip(p, 42, 48, 215, 110));
    CHECK(!tidal_pixels_resize(p, 1, 1));
    CHECK(tidal_pixels_line(p, 56, 125, 275, 125, 1, 0xff1234, 255));
    CHECK(tidal_pixels_pop_clip(p));
    CHECK(!tidal_pixels_pop_clip(p));
    CHECK(tidal_pixels_rect(p, 240, 46, 20, 20, 8, 0x56b992, 255));
    advance = tidal_pixels_measure(title, sizeof(title) - 1, 32, 1, 0);
    CHECK(advance > 0);
    CHECK(advance == tidal_pixels_text(p, 56, 54, title, sizeof(title) - 1, 32, 1, 0, 0xf8fffa, 255));
    CHECK(tidal_pixels_pixel(p, 3, 4, 0x313149, 255));
    input = tidal_pixels_input(p, 100);
    CHECK(input);
    for (unsigned i = 0; i < 100; i++) input[i] = (uint8_t)i;
    CHECK(tidal_pixels_mask(p, input, 100, 10, 10, 0, 0, 0x00ffbb, 255));
    CHECK(tidal_pixels_composite(p, input, 99, 11, 3, 8, 7, 11, 3, 0, 255));
    if (argc == 2) CHECK(compare_rgb(argv[1], tidal_pixels_data(p)));

    /* Inspect encoded bytes without sending anything to a terminal. */
    CHECK(tidal_pixels_kitty(p, 32, 40, 18) > bytes);
    CHECK(tidal_pixels_output(p) && memcmp(tidal_pixels_output(p), "\x1b_Ga=T", 6) == 0);
    CHECK(tidal_pixels_remove_kitty(p, 32) >= 6);
    CHECK(tidal_pixels_output(p) && memcmp(tidal_pixels_output(p), "\x1b_Ga=d", 6) == 0);
    CHECK(!tidal_pixels_kitty(p, 0, 40, 18) && !tidal_pixels_output(p));
    CHECK(tidal_pixels_resize(p, 8, 1));
    CHECK(tidal_pixels_width(p) == 8 && tidal_pixels_height(p) == 1);
    for (unsigned i = 0; i < 24; i++) CHECK(tidal_pixels_data(p)[i] == 0);
done:
    if (p) tidal_pixels_destroy(p);
    if (!status) {
        puts("PASS Tidal Pixels C ABI 1");
        if (argc == 2) printf("PASS C and Wasm agree on all %d RGB bytes\n", bytes);
    }
    return status;
}
