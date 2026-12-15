/* Compile with -fno-builtin so that math calls exercise ELF relocations. */
#include <math.h>
#include "tidal.h"
#include "tidal_pixels.h"

extern void sincosf(float, float *, float *);
static double (*volatile saved_floor)(double) = floor;

int main(int argc, char **argv) {
    (void)argv;
    if (VERSION() != 1) return 1;
#ifdef CHECK_ENV
    /* NO_COLOR comes from the host process, even before terminal setup. */
    if (tidal_terminal_mode() != 2) return 5;
#endif
    if (saved_floor != &floor || saved_floor(argc + 0.75) != 1.0) return 2;
    if (round(argc + 0.75) != 2.0 || roundf(-argc - 0.5f) != -2.0f) return 3;
    float s, c;
    sincosf((float)argc, &s, &c);
    if (!(s > 0.84f && s < 0.85f && c > 0.54f && c < 0.55f)) return 4;
    return 0;
}
