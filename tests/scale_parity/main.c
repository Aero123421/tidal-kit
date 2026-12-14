#undef NDEBUG /* The test exercises API calls inside assert even in optimized builds. */
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <tidal.h>

static void row(const double *values, uint32_t count) {
    for (uint32_t i = 0; i < count; ++i) {
        if (i) putchar(',');
        printf("%.0f", isnan(values[i]) ? -1.0 : values[i]);
    }
    putchar(0);
}

int main(void) {
    tidal_scale x, y, rev;
    assert(tidal_scale_init(&x, TIDAL_SCALE_LINEAR, 1750000000, 1750000100, 0, 600));
    assert(tidal_scale_init(&y, TIDAL_SCALE_LOG, 1, 10000, 80, 0));
    assert(tidal_scale_init(&rev, TIDAL_SCALE_LOG, 100, 1, 0, 100));
    double p[3], ticks[7], samples[] = {0, 1, 10, 100, 1000, 10000, 10001, NAN};
    assert(tidal_scale_project(&x, 1750000001, p));
    assert(tidal_scale_project(&x, 1750000010, p + 1));
    assert(tidal_scale_invert(&x, 60, p + 2));
    row(p, 3);
    for (uint32_t inverse = 0; inverse < 2; ++inverse) {
        assert(tidal_scale_map(&y, samples, samples, 8, inverse));
        row(samples, 8);
    }
    uint32_t n = tidal_scale_ticks(&rev, ticks, 7);
    assert(n <= 7);
    row(ticks, n);
    assert(tidal_scale_init(&x, TIDAL_SCALE_LINEAR, 1, 5, 8, 0));
    double xs[] = {0, 1, 1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 5, 6};
    double ys[] = {2, 100, 1000, 10, 100, 0, 1, 10, 1, 1e5, 100, NAN, 1, 3};
    p[0] = tidal_series_nearest(&x, xs, 14, 7);
    p[1] = tidal_series_nearest(&x, xs, 14, 4);
    p[2] = tidal_series_nearest(&x, xs, 14, 0);
    row(p, 3);
    tidal_series_point points[14];
    double values[56];
    n = tidal_series_points(&x, &y, xs, ys, 14, points, 14);
    assert(n <= 14);
    for (uint32_t i = 0; i < n; ++i) {
        values[4*i] = points[i].index;
        values[4*i+1] = points[i].x;
        values[4*i+2] = points[i].y;
        values[4*i+3] = points[i].move;
    }
    row(values, 4*n);
    return 0;
}
