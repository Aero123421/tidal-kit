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
    return 0;
}
