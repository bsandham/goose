#include <stdint.h>

/* A separate translation unit makes the four stored elements visible to a
   caller outside the benchmark loop, even for an inlined ring constructor. */
int64_t ring_read_sample(const int64_t *first, const int64_t *second,
                         const int64_t *third, const int64_t *fourth, int64_t index) {
    switch (index & 3) {
        case 0: return *first;
        case 1: return *second;
        case 2: return *third;
        default: return *fourth;
    }
}
