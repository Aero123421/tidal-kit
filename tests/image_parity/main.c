#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <tidal.h>
#include <tidal_pixels.h>

/* Calls must still execute when optimized builds define NDEBUG. */
#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "Failed at line %d: %s\n", __LINE__, #expr); \
    return 1; \
} } while (0)

static int path_scene(void) {
    const tidal_path_command commands[] = {
        {TIDAL_PATH_MOVE, 3, 3, 0, 0, 0, 0},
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
    const tidal_transform t = {1.5f, 0, 0, 1.25f, 4, 2};
    tidal_pixels_path *path = tidal_pixels_path_create(commands, 10, 0.125f);
    tidal_pixels_ctx *p = tidal_pixels_create(48, 32);
    CHECK(path && p);
    CHECK(tidal_pixels_clear(p, 0x172330));
    CHECK(tidal_pixels_fill_path(p, path, &t, TIDAL_EVEN_ODD, 0x64ced3, 178));
    CHECK(tidal_pixels_stroke_path(p, path, &t, 1.75f, 0xffdf97, 211));
    CHECK(putchar(tidal_pixels_width(p)) != EOF && putchar(tidal_pixels_height(p)) != EOF);
    CHECK(putchar(tidal_pixels_path_contains(path, &t, TIDAL_EVEN_ODD, 17, 12)) != EOF);
    CHECK(putchar(tidal_pixels_path_contains(path, &t, TIDAL_NON_ZERO, 17, 12)) != EOF);
    CHECK(putchar(tidal_pixels_path_contains_stroke(path, &t, 1.75f, 9, 6)) != EOF);
    tidal_path_bounds bounds;
    tidal_path_nearest near_point;
    CHECK(tidal_pixels_path_bounds(path, &t, 1.5f, &bounds) == 1);
    CHECK(bounds.min_y == 5 && bounds.min_x < 19 && bounds.max_x > 19);
    CHECK(tidal_pixels_path_nearest(path, &t, 19, 2.75f, &near_point) == 1);
    CHECK(near_point.x == 19 && near_point.y == 5.75 && near_point.distance == 3);
    CHECK(near_point.t == 0.5 && near_point.segment == 0 && near_point.reserved == 0);
    tidal_transform flip = {2, 0, 0, -4, 8, 12};
    float pt[2];
    CHECK(tidal_pixels_transform_vector(&flip, 3, 5, pt) && pt[0] == 6 && pt[1] == -20);
    CHECK(tidal_pixels_transform_inverse(&flip, &flip));
    CHECK(tidal_pixels_transform_point(&flip, 14, -8, pt) && pt[0] == 3 && pt[1] == 5);
    CHECK(fwrite(tidal_pixels_data(p), 48 * 32 * 3, 1, stdout) == 1);
    tidal_pixels_ctx *dest = tidal_pixels_create(50, 26);
    tidal_image_view view;
    uint32_t hit[2] = {0, 0};
    CHECK(dest && tidal_pixels_clear(dest, 0x03172f));
    CHECK(tidal_pixels_color_at(NULL, 0, 0) == UINT32_MAX);
    CHECK(tidal_pixels_color_at(dest, 50, 0) == UINT32_MAX);
    CHECK(tidal_pixels_color_at(dest, 0, UINT32_MAX) == UINT32_MAX);
    CHECK(tidal_pixels_view_init(&view, 48, 32, 20, 20));
    CHECK(tidal_pixels_view_pixel_at(&view, 2, 1, hit) == 0);
    CHECK(tidal_pixels_view_pixel_at(&view, 10, 10, hit) == 1 && hit[0] == 24 && hit[1] == 16);
    CHECK(tidal_pixels_draw_view(dest, p, &view, 1, 2, TIDAL_SAMPLE_AUTO, 255));
    CHECK(tidal_pixels_view_zoom_at(&view, 4, 10, 10));
    CHECK(tidal_pixels_view_drag(&view, 2.5, -1.25));
    CHECK(tidal_pixels_view_resize(&view, 22, 18));
    CHECK(tidal_pixels_view_pixel_at(&view, 11, 9, hit) == 1 && hit[0] == 22 && hit[1] == 16);
    CHECK(tidal_pixels_draw_view(dest, p, &view, 24, 1, TIDAL_SAMPLE_NEAREST, 221));
    CHECK(tidal_pixels_push_clip(dest, 42, 15, 7, 9));
    CHECK(tidal_pixels_color_at(dest, 0, 0) == 0x03172f);
    CHECK(tidal_pixels_draw_view(dest, p, &view, 39, 13, TIDAL_SAMPLE_LINEAR, 197));
    CHECK(tidal_pixels_pop_clip(dest));
    CHECK(fwrite(tidal_pixels_data(dest), 50 * 26 * 3, 1, stdout) == 1);
    tidal_pixels_destroy(dest);

    const tidal_gradient linear = {
        TIDAL_GRADIENT_LINEAR, TIDAL_GRADIENT_REPEAT, 4, 20, 14, 28, 14,
        {{0, 0x123456, 255}, {0.5f, 0xd34e73, 192}, {0.5f, 0x34dda0, 240}, {1, 0xff0022, 0}}
    };
    tidal_gradient radial = linear, sweep = linear;
    radial.kind = TIDAL_GRADIENT_RADIAL;
    radial.spread = TIDAL_GRADIENT_REFLECT;
    sweep.kind = TIDAL_GRADIENT_SWEEP;
    sweep.spread = TIDAL_GRADIENT_PAD;
    const tidal_gradient *paints[] = {&linear, &radial, &sweep};
    const float points[][2] = {{20, 14}, {24, 14}, {14, 14}, {20, 4}, {30, 14}};
    for (size_t i = 0; i < 3; i++) {
        for (size_t j = 0; j < 5; j++) {
            uint32_t sample[2];
            CHECK(tidal_pixels_sample_gradient(paints[i], points[j][0], points[j][1], sample));
            CHECK(sample[0] <= 0xffffff && sample[1] <= 255);
            CHECK(putchar(sample[0] >> 16) != EOF && putchar((sample[0] >> 8) & 255) != EOF);
            CHECK(putchar(sample[0] & 255) != EOF && putchar(sample[1]) != EOF);
        }
    }
    CHECK(tidal_pixels_clear(p, 0x0e1624));
    CHECK(tidal_pixels_push_clip(p, 10, 3, 29, 19));
    CHECK(tidal_pixels_paint_rect(p, 2, 4, 34, 23, 7, &linear, 205));
    CHECK(tidal_pixels_fill_gradient(p, path, &t, TIDAL_NON_ZERO, &radial, 183));
    CHECK(tidal_pixels_stroke_gradient(p, path, &t, 2.25f, &sweep, 229));
    CHECK(tidal_pixels_pop_clip(p));
    const tidal_path_command curves[] = {
        {TIDAL_PATH_ARC, 39, 23, 6, 6, 0, -1.57079632679f},
        {TIDAL_PATH_LINE, 39, 23, 0, 0, 0, 0},
        {TIDAL_PATH_CLOSE, 0, 0, 0, 0, 0, 0},
        {TIDAL_PATH_ARC, 35, 27, 10, 3, 0.25f, 4.25f},
        {TIDAL_PATH_CLOSE, 0, 0, 0, 0, 0, 0}
    };
    tidal_pixels_path *arcs = tidal_pixels_path_create(curves, 5, 0.125f);
    CHECK(arcs && tidal_pixels_fill_gradient(p, arcs, NULL, TIDAL_EVEN_ODD, &sweep, 199));
    CHECK(tidal_pixels_stroke_path(p, arcs, NULL, 1.25f, 0xffda86, 231));
    tidal_pixels_path_destroy(arcs);
    CHECK(fwrite(tidal_pixels_data(p), 48 * 32 * 3, 1, stdout) == 1);
    const uint32_t png_len = tidal_pixels_encode_png(p);
    const uint8_t *png = tidal_pixels_output(p);
    CHECK(png_len && png && fwrite(png, 1, png_len, stdout) == png_len);
    tidal_pixels_path_destroy(path);
    tidal_pixels_destroy(p);
    return 0;
}

static int trace_scene(void) {
    const float sparse[] = {0, 7, NAN, 4, INFINITY, -2, 9};
    float dense[97];
    for (int i = 0; i < 97; ++i) dense[i] = (i >= 32 && i < 58) ? NAN : 1;
    dense[6] = 7;
    dense[81] = 6;
    dense[96] = 0;
    const float *values[] = {sparse, dense};
    const tidal_pixels_plot plots[] = {{2, 1, 32, 11, 4, 7, 0, 7}, {2, 15, 28, 11, 4, 97, 0, 7}};
    tidal_pixels_ctx *p = tidal_pixels_create(36, 27);
    CHECK(p && tidal_pixels_clear(p, 0x07101f));
    CHECK(!tidal_pixels_trace(p, &plots[0], sparse, 17, 0x69e1e5, 255));
    CHECK(tidal_pixels_trace(p, &plots[0], sparse, 1.75f, 0x69e1e5, 255));
    CHECK(tidal_pixels_push_clip(p, 2, 15, 25, 11));
    CHECK(tidal_pixels_trace(p, &plots[1], dense, 2.25f, 0xe68047, 183));
    CHECK(tidal_pixels_pop_clip(p));
    for (int lane = 0; lane < 2; ++lane) {
        for (uint32_t i = 0; i < plots[lane].count; ++i) {
            float pt[2] = {-1, -1};
            uint32_t hit = tidal_pixels_trace_point(&plots[lane], i, values[lane][i], pt);
            CHECK(hit == 1 || (hit == 0 && pt[0] == -1 && pt[1] == -1));
            CHECK(putchar(hit ? (int)(4 * pt[0]) : 255) != EOF);
            CHECK(putchar(hit ? (int)(4 * pt[1]) : 255) != EOF);
        }
    }
    CHECK(fwrite(tidal_pixels_data(p), 36 * 27 * 3, 1, stdout) == 1);
    tidal_pixels_destroy(p);
    return 0;
}

static int atlas_scene(void) {
    uint8_t atlas[34];
    const char label[] = "海g月";
    tidal_pixels_ctx *p = tidal_pixels_create(48, 54);
    CHECK(p && tidal_pixels_clear(p, 0));
    CHECK(fread(atlas, sizeof atlas, 1, stdin) == 1);
    CHECK(tidal_pixels_set_atlas(p, atlas, sizeof atlas));
    for (int row = 0; row < 3; ++row) {
        if (row == 2) CHECK(tidal_pixels_set_atlas(p, NULL, 0));
        const float size = row == 1 ? 15 : 16;
        tidal_text_metrics m;
        CHECK(tidal_pixels_metrics(p, label, sizeof label - 1, size, 1, 0.375f, &m));
        CHECK(tidal_pixels_text(p, 2, row * 18, label, sizeof label - 1, size, 1, 0.375f,
                                0xffffff, 255) == m.advance);
        /* Serialize the fields as little-endian words without struct padding. */
        const float fields[] = {m.advance, m.baseline, m.left, m.top, m.right, m.bottom};
        uint32_t words[8];
        memcpy(words, fields, sizeof fields);
        words[6] = m.fallback;
        words[7] = m.missing;
        for (int i = 0; i < 8; ++i)
            for (int shift = 0; shift < 32; shift += 8)
                CHECK(putchar((words[i] >> shift) & 255) != EOF);
    }
    CHECK(fwrite(tidal_pixels_data(p), 48 * 54 * 3, 1, stdout) == 1);
    tidal_pixels_destroy(p);
    return 0;
}

int main(void) {
#ifdef _WIN32
    CHECK(_setmode(_fileno(stdin), _O_BINARY) >= 0);
    CHECK(_setmode(_fileno(stdout), _O_BINARY) >= 0);
#endif
    CHECK(path_scene() == 0);
    CHECK(trace_scene() == 0);
    CHECK(atlas_scene() == 0);
    tidal_pixels_ctx *p = tidal_pixels_create(13, 7);
    CHECK(p);
    CHECK(tidal_pixels_gradient(p, 0, 0, 13, 7, 0, 0x123456, 0x341142, 255));
    CHECK(tidal_pixels_push_clip(p, 2, 1, 9, 5));
    CHECK(tidal_pixels_rect(p, 0, 2, 8, 5, 2, 0x20cf95, 170));
    CHECK(tidal_pixels_line(p, 1, 6, 10, 0, 1.5f, 0xffcc66, 204));
    CHECK(tidal_pixels_pop_clip(p));
    CHECK(tidal_pixels_circle(p, 10, 4, 2, 0x759bff, 180));
    CHECK(tidal_pixels_pixel(p, 12, 0, 0xff0099, 255));
    const uint8_t *rgb = tidal_pixels_data(p);
    const uint32_t len = 13 * 7 * 3;
    CHECK(rgb && fwrite(rgb, 1, len, stdout) == len);

    const uint32_t modes[] = {TIDAL_IMAGE_QUADRANTS, TIDAL_IMAGE_HALF, TIDAL_IMAGE_MONO, TIDAL_IMAGE_QUADRANTS};
    for (uint32_t fit = TIDAL_IMAGE_CONTAIN; fit <= TIDAL_IMAGE_COVER; fit++) {
        for (int i = 0; i < 4; i++) {
            tidal_ctx *ui = tidal_create(10, 5);
            CHECK(ui);
            if (i == 3) CHECK(tidal_set_mode(ui, 2));
            CHECK(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            uint8_t text[256];
            uint32_t n = tidal_snapshot(ui, text, sizeof text);
            CHECK(n && n <= sizeof text);
            CHECK(fwrite(text, 1, n, stdout) == n && putchar(0) != EOF);
            n = tidal_render(ui);
            CHECK(n && n != TIDAL_RENDER_ERROR);
            CHECK(fwrite(tidal_output(ui), 1, n, stdout) == n && putchar(0) != EOF);
            CHECK(tidal_draw_rgb(ui, 2, 1, 12, 7, rgb, len, 13, 7, fit, modes[i], 0x345678));
            CHECK(tidal_render(ui) == 0);
            tidal_destroy(ui);
        }
    }
    tidal_pixels_destroy(p);
    return fflush(stdout) == 0 ? 0 : 1;
}
