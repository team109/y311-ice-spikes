#pragma once
#include "noise.cuh"
#include "phase309.h"
struct alignas(8) NarrowMap {
    u32 lo, hi;
};
inline std::vector<NarrowMap> makeMap(const std::vector<Rng> &jumps) {
    std::vector<NarrowMap> m(stride);
    for (int i = 0; i < stride; i++) {
        auto at = [&](int k) {
            Rng r = jumps[k * stride + i];
            r.advance();
            return p309::narrow(r.a, r.b);
        };
        m[i] = {at(15) | (at(14) << 16), at(31) | (at(30) << 16)};
    }
    return m;
}
DEV NarrowMap coarsePair(const NarrowMap *m, Rng r) {
    NarrowMap p{};
#pragma unroll
    for (int i = 0; i < 16; i++) {
        auto a = m[(i << 8) + uint8_t((i < 8 ? r.a : r.b) >> (8 * (i & 7)))];
        p.lo ^= a.lo;
        p.hi ^= a.hi;
    }
    return p;
}
DEV float coarse309(const p309::Table *t, u32 p) {
    return t->coarse[p309::index(p, 0)][p309::index(p >> 16, 1)];
}
DEV float rank309(const Rng *lut, const p309::Table *t, Rng r, int k) {
    float y[6], x[3], z[3];
#pragma unroll
    for (int j = 0; j < 6; j++) {
        Rng a = jump(lut, r, k - j);
        if (j < 3)
            x[j] = a.origin();
        else
            a.advance();
        y[j] = frac(a.origin() + float(scale * 31 * (1 << j)));
        if (j < 3)
            z[j] = a.origin();
    }
    return p309::score(*t, y, x[1] - 2 * x[0], z[1] - 2 * z[0], x[2] - 2 * x[1], z[2] - 2 * z[1]);
}
