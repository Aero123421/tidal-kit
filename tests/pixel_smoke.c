/* C11 smoke test. Run standalone or pass an RGB24 reference file as argv[1]. */
#include <tidal_pixels.h>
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

int main(int argc, char **argv) {
    tidal_pixels_ctx *p = NULL;
    int status = 0;
    const char title[] = "Tidal Kit";
    const uint8_t mask[] = {0, 255, 128, 255, 128, 0};
    const uint8_t first_row[] = {0, 0, 0, 255, 0, 0, 128, 0, 0};
    const uint8_t *frame;
    uint8_t *input;

    CHECK(argc == 1 || argc == 2);
    CHECK(tidal_pixels_version() == TIDAL_PIXELS_ABI_VERSION);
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
    float advance = tidal_pixels_measure(title, sizeof(title) - 1, 32, 1, 0);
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
