#pragma once
#include "rank.cuh"
#include <algorithm>
#include <cstdio>
#include <stdexcept>
#include <string>
struct Plan {
    int goal = 309, reach = 45, radius = 24, tries = 3;
    float early = .75f, rank = 3.75f, coarse = 1.065f, peak = 1.125f, mass = 34, band = 0;
    int legacy = 0;
};
constexpr u64 mul = 0x5deece66dULL;
constexpr int copies = 245, border = 29999968;
struct Site {
    int x, z;
};
struct Candidate {
    i64 seed;
    int x, z, vx, vz, attempt;
    float b[4];
};
struct Result {
    i64 seed;
    int x, z, g, ax, az, attempt;
    float b, s;
};
struct Peak {
    int side;
    float x, z;
};
struct Tile {
    int peak;
    float x, z;
};
struct Decor {
    u64 ax, az;
    HD explicit Decor(u64 seed) {
        Rng r = randomFor(seed);
        ax = r.worldgenLong() | 1;
        az = r.worldgenLong() | 1;
    }
    HD Rng stream(u64 seed, int bx, int bz) const {
        return randomFor(((ax * bx + az * bz) ^ seed) + 40000);
    }
};
HD int draw26(u64 &s) {
    unsigned a;
    do {
        s = s * mul + 11;
        a = unsigned(s >> 17) & 0x7fffffffu;
    } while (a >= (0x80000000u / 26) * 26);
    return int(a % 26);
}
HD int region(int x) {
    return (x + 72 + 60000 * 544) / 544 - 60000;
}
HD u64 saltX(int r) {
    return 341873128712ULL * r;
}
HD u64 saltZ(int r) {
    return 132897987541ULL * r + 10387312;
}
HD Site village(u64 seed, int x, int z) {
    int a = region(x), b = region(z);
    u64 s = (seed + saltX(a) + saltZ(b)) ^ mul;
    return {a * 544 + 16 * draw26(s), b * 544 + 16 * draw26(s)};
}
HD int bounded(Rng &r, unsigned n) {
    unsigned v;
    do
        v = r.next() >> 33;
    while (v >= 0x80000000u / n * n);
    return v % n;
}
// H52 iff lift=3, cone=10, tall roll=0 and extra=29. Radius is then
// always at least two. Failed attempts only advance x and z in this model.
HD bool tallest(Rng r) {
    if ((r.next() >> 62) != 3 || (r.next() >> 62) != 3)
        return false;
    r.advance();
    return bounded(r, 60) == 0 && bounded(r, 30) == 29;
}
HD int road(int i) {
    return i ? 3 : -3;
}
HD float threshold(int g) {
    return (16.f / (256 - g) - 1) * (5.f / 64);
}
HD int image(float origin, int i) {
    constexpr int step = int(common);
    return int(nearbyintf(origin + i * float(common - step))) + i * step;
}
HD float phaseOrigin(float x, int a) {
    double t = x * (4 / scale) + a * period;
    return float(t - nearbyint(t / common) * common);
}
DEV float field(const Field &f, float x, float z) {
    float v = 0;
#pragma unroll 1
    for (int j = 0; j < levels; j++) {
        int k = 1 << j;
        v += sample(f.n[j], x * k, z * k) * (.5f / k);
    }
    return v;
}
DEV float phase(const Field &m, float x, float z, int k) {
    return field(m, x, z) * (k == 15 ? -256.f : 256.f);
}
DEV float wrapCell(int x, double f) {
    double q = x * f;
    return float(q - nearbyint(q / 256) * 256);
}
DEV float raw(const Field &f, const Field &m, int k, int x, int z) {
    float a = field(f, wrapCell(x, scale), wrapCell(z, scale));
    float b = phase(m, wrapCell(x, scale * 3.2), wrapCell(z, scale * 3.2), k);
    return a * fminf(1, fmaxf(0, .5f + .05f * b));
}
DEV float roadNoise(const Field &f, const Field &m, int k, int x, int z) {
    float b = 0;
    for (int a = 0; a <= (x % 4 != 0); a++)
        for (int e = 0; e <= (z % 4 != 0); e++) {
            int wx = a ? x & 3 : 4 - (x & 3), wz = e ? z & 3 : 4 - (z & 3);
            b += wx * wz * raw(f, m, k, (x >> 2) + a, (z >> 2) + e);
        }
    return b * (1.f / 16);
}
// A saturating approximation to the empirical climate CDF. One high
// sample must not outweigh an entire 4x4 patch of usable road columns.
HD float useful(float b, int goal) {
    float x = b - threshold(goal - 58);
    float t = fminf(1.f, fmaxf(0.f, (x - .843f) * 13.333333f));
    return t * t;
}
HD float meritAt(float b, const Plan &p) {
    float a = useful(b, p.goal);
    if (p.band > 0)
        a *= 1 - p.band * useful(b, p.goal + 1);
    return a;
}
HD float sqr(float a) {
    return a * a;
}
HD bool upZ(int g) {
    return (g & 11) == 9;
}
HD bool downZ(int g) {
    return (g & 11) == 11;
}
inline p309::Table readTable(const std::string &path) {
    p309::Table t{};
    FILE *f = fopen(path.c_str(), "rb");
    if (!f)
        throw std::runtime_error("Missing table " + path);
    bool ok = fread(&t, sizeof t, 1, f) == 1;
    fclose(f);
    if (!ok)
        throw std::runtime_error("Table read failed");
    return t;
}
