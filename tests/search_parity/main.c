#undef NDEBUG /* The test exercises API calls inside assert even in optimized builds. */
#include <assert.h>
#include <stdio.h>
#include <tidal.h>
#include "fixtures.h"

#define ROWS(offsets) (sizeof(offsets) / sizeof((offsets)[0]) - 1)

int main(void) {
    const uint32_t count = ROWS(labels_at);
    for (uint32_t i = 0; i < ROWS(queries_at); i++) {
        const uint8_t *q = queries + queries_at[i];
        uint32_t n = queries_at[i + 1] - queries_at[i], hits[ROWS(labels_at)], span[2];
        uint32_t total = tidal_filter(labels, sizeof labels, labels_at, count, q, n, hits, count);
        if (n > 512) {
            assert(total == UINT32_MAX && tidal_find(NULL, 0, q, n, span) == UINT32_MAX);
            puts("limit");
            continue;
        }
        uint32_t first[2] = {99, 99};
        assert(total <= count);
        assert(tidal_filter(labels, sizeof labels, labels_at, count, q, n, first, 1) == total);
        assert(first[0] == (total ? hits[0] : 99) && first[1] == 99);
        for (uint32_t start = 0; start <= count; ++start) {
            uint32_t suffix[ROWS(labels_at)], before = 0;
            while (before < total && hits[before] < start) ++before;
            assert(tidal_filter_from(labels, sizeof labels, labels_at, count, start,
                                     q, n, suffix, count) == total - before);
            for (uint32_t j = before; j < total; ++j)
                assert(suffix[j - before] == hits[j]);
        }
        for (uint32_t j = 0; j < total; j++) {
            uint32_t k = hits[j];
            assert(k < count);
            uint32_t start = labels_at[k], len = labels_at[k + 1] - start;
            assert(tidal_find(labels + start, len, q, n, span) == 1);
            printf("%u:%u:%u ", k, span[0], span[1]);
        }
        puts("");
    }
}
