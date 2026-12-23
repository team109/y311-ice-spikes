#pragma once
#include "core.cuh"
#include "climate.h"
inline u32 next32(u64 &s) {
    s = s * mul + 11;
    return u32(s >> 16);
}
inline u64 nextLong(u64 &s) {
    u64 h = next32(s);
    return (h << 32) + u64(int32_t(next32(s)));
}
// Recover the exact snowy meeting point before any terrain-dependent
// jigsaw expansion. Rotation precedes the draw from the 306-weight pool.
inline Site meeting(u64 seed, int vx, int vz) {
    u64 s = seed ^ mul;
    u64 sx = nextLong(s), sz = nextLong(s);
    s = (seed ^ (sx * (vx / 16)) ^ (sz * (vz / 16))) ^ mul;
    int r = next32(s) >> 30;
    u32 k;
    do
        k = next32(s) >> 1;
    while (k >= 0x80000000u / 306 * 306);
    k %= 306;
    if (k >= 300)
        k = (k - 300) * 50;
    int u = k < 100 ? 11 : k < 150 ? 10 : 6, v = k < 100 ? 7 : k < 150 ? 8 : 6;
    while (r--) {
        int a = u;
        u = -v;
        v = a;
    }
    // Java integer division truncates toward zero, including negative chunks.
    return {(2 * vx + u) / 2, (2 * vz + v) / 2};
}
inline bool evaluate(const Candidate &c, int goal, Result &out) {
    auto v = village(c.seed, c.x, c.z);
    if (v.x != c.vx || v.z != c.vz)
        return false;
    auto pt = meeting(c.seed, v.x, v.z);
    if (!climate::snowy(c.seed, pt.x, pt.z, true))
        return false;
    int need = goal - 58, first = 255;
    for (int g = need; g <= 254; g++) {
        if (climate::ice(c.seed, c.x, g + 7, c.z)) {
            first = g;
            break;
        }
    }
    if (first == 255)
        return false;
    float best = -1e9f;
    for (int a = 0; a < 4; a++) {
        if (c.b[a] < threshold(first) + .807f)
            continue;
        int x = c.x + road(a / 2), z = c.z + road(a % 2);
        float s = climate::score(c.seed, x, z, c.b[a]);
        if (s < threshold(first) - .009f || s <= best)
            continue;
        int g = first;
        while (g < 254 && s > threshold(g + 1))
            g++;
        best = s;
        out = {c.seed, c.x, c.z, g, x, z, c.attempt, c.b[a], s};
    }
    return best > 0;
}
inline void printRow(const Result &r) {
    printf("%lld %d %d %d 52 %d %d %d 6 -1 %.7f %.7f %d\n", (long long)r.seed, r.x, r.z, r.g + 6,
           r.g + 57, r.ax, r.az, r.b, r.s, r.attempt);
}
