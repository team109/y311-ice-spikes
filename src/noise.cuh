#pragma once
#ifdef __CUDACC__
#include <cuda_runtime.h>
#endif
#include <cmath>
#include <cstdint>
#include <vector>

#ifdef __CUDACC__
#define HD __host__ __device__ __forceinline__
#define DEV __device__ __forceinline__
#else
#define HD inline
#define DEV inline
inline unsigned __umulhi(unsigned a, unsigned b) {
    return (uint64_t(a) * b) >> 32;
}
inline int __float2int_rd(float a) {
    return int(floorf(a));
}
#endif
using u64 = uint64_t;
using u32 = uint32_t;
using i64 = int64_t;
constexpr double scale = 684.412 / 32768;  // cells -> octave -15
constexpr double period = 4 * 256 / scale; // blocks, L and U
constexpr double common = 5 * period;      // also repeats the main noise

HD u64 rot(u64 x, int k) {
    return (x << k) | (x >> (64 - k));
}

HD u64 mix64(u64 x) {
    x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9ULL;
    x = (x ^ (x >> 27)) * 0x94d049bb133111ebULL;
    return x ^ (x >> 31);
}

struct alignas(16) Rng {
    u64 a, b;
    HD void advance() {
        b ^= a;
        a = rot(a, 49) ^ b ^ (b << 21);
        b = rot(b, 28);
    }
    HD u64 next() {
        u64 r = rot(a + b, 17) + a;
        advance();
        return r;
    }
    HD u64 worldgenLong() {
        u64 hi = next() & 0xffffffff00000000ULL;
        return hi + u64(int32_t(next() >> 32));
    }
    HD float origin() { return float(next() >> 40) * 0x1p-16f; }
    HD void add(Rng r) {
        a ^= r.a;
        b ^= r.b;
    }
};

HD Rng randomFor(u64 seed) {
    u64 x = seed ^ 0x6a09e667f3bcc909ULL;
    return {mix64(x), mix64(x + 0x9e3779b97f4a7c15ULL)};
}

HD Rng terrain(u64 seed) {
    auto r = randomFor(seed);
    return {r.next() ^ 0x1ee555222ef96f14ULL, r.next() ^ 0xe2bedfdbebe43d33ULL};
}

// Xoroshiro's transition is linear over GF(2). Tabulate each input byte's
// contribution for each octave, so a jump costs 16 loads and XORs. Perlin
// consumes 3 origins + 256 swaps. Extremely rare extra rejection draws are
// ignored in this search. The independent verifier uses the full generator.
constexpr int stride = 16 * 256;
std::vector<Rng> jumpTables() {
    std::vector<Rng> lut(40 * stride);
    for (int bit = 0; bit < 128; ++bit) {
        u64 mask = 1ULL << (bit & 63);
        Rng r{bit < 64 ? mask : 0, bit >= 64 ? mask : 0};
        for (int k = 0; k < 40; ++k) {
            auto p = lut.data() + k * stride + (bit / 8) * 256;
            int n = 1 << (bit & 7);
            for (int i = 0; i < n; ++i) {
                p[i + n] = p[i];
                p[i + n].add(r);
            }
            for (int i = 0; i < 259; ++i)
                r.advance();
        }
    }
    return lut;
}

DEV Rng jump(const Rng *lut, Rng r, int octave) {
    Rng t{};
    lut += octave * stride;
#pragma unroll
    for (int i = 0; i < 16; ++i) {
        u64 word = i < 8 ? r.a : r.b;
        t.add(lut[i * 256 + uint8_t(word >> (8 * (i & 7)))]);
    }
    return t;
}

HD float fade(float t) {
    return t * t * t * (t * (6 * t - 15) + 10);
}
HD float lerp1(float a, float b, float t) {
    return a + t * (b - a);
}
HD float frac(float v) {
    return v - floorf(v);
}

struct Side {
    i64 seed;
    int first; // RNG ordinal of the strongest octave, 15 or 31
};

struct Noise {
    float x, z, dy, fy;
    int iy;
    uint8_t p[256];

    DEV int at(int i) const { return p[uint8_t(i)]; }
    DEV int top(int x) const { return at(at(x) + iy + 1); }

    DEV void init(Rng r, float ys) {
        x = r.origin();
        float y = r.origin() + 31 * ys;
        z = r.origin();
        iy = int(y);
        y -= iy;
        fy = fade(y);
        dy = ys == 0 ? y : y - floorf(fminf(y / ys, 31.f) + 1e-7f) * ys;
#pragma unroll 8
        for (int i = 0; i < 256; ++i)
            p[i] = i;
#pragma unroll 4
        for (int i = 0; i < 256; ++i) {
            int j = i + __umulhi(u32(r.next()), 256 - i);
            uint8_t tmp = p[i];
            p[i] = p[j];
            p[j] = tmp;
        }
    }
};

// Same 16 gradient directions as the Java sampler. Only the high Y section
// contributes at many peaks, but even a small bottom weight matters at -15.
DEV float dot3(int g, float x, float y, float z) {
    g &= 15;
    float a = g < 8 ? x : y;
    float b = g < 4 ? y : (g & 13) == 12 ? x : z;
    return (g & 1 ? -a : a) + (g & 2 ? -b : b);
}

DEV float strip(const Noise &n, int i, float x, float y, float z, float t) {
    return lerp1(dot3(n.at(i), x, y, z), dot3(n.at(i + 1), x, y, z - 1), t);
}

DEV float sample(const Noise &n, float x, float z) {
    x += n.x;
    z += n.z;
    int a = __float2int_rd(x), b = __float2int_rd(z);
    x -= a;
    z -= b;
    int l = n.at(a) + n.iy, r = n.at(a + 1) + n.iy;
    float f = fade(x), t = fade(z), y = n.dy;
    float lo = lerp1(strip(n, n.at(l) + b, x, y, z, t), strip(n, n.at(r) + b, x - 1, y, z, t), f);
    float hi = lerp1(strip(n, n.at(l + 1) + b, x, y - 1, z, t),
                     strip(n, n.at(r + 1) + b, x - 1, y - 1, z, t), f);
    return lerp1(lo, hi, n.fy);
}

// The permutation shuffle has serial random swaps. Build each table in
// shared memory, so the swaps do not generate global memory transactions.
constexpr int initThreads = 128;
constexpr int levels = 8;
struct Field {
    Noise n[levels];
};
struct Climate {
    Noise pair[5][2];
};

#ifdef __CUDACC__
// Salts and amplitudes match cubiomes init_climate_seed / xOctaveInit.
// T(-10), H(-8,-7), E(-9,-8). Each pair shares a field salt and differs
// in the two RNG draws that are mixed with its octave salt.
__device__ __constant__ Rng salts[] = {{0x5c7e6b29735f0d7fULL, 0xf7d86f1bbc734988ULL},
                                       {0x81bb4d22e8dc168eULL, 0xf1c8b4bea16303cdULL},
                                       {0xd02491e6058f6fd8ULL, 0x4792512c94c17a80ULL}};
__device__ __constant__ Rng octaves[] = {{0x36d326eed40efeb2ULL, 0x5be9ce18223c636aULL},
                                         {0x0ef68ec68504005eULL, 0x48b6bf93a2789640ULL},
                                         {0xf11268128982754fULL, 0x257a1d670430b0aaULL},
                                         {0x082fe255f8be6631ULL, 0x4e96119e22dedc81ULL},
                                         {0x0ef68ec68504005eULL, 0x48b6bf93a2789640ULL}};

__global__ void prepareClimate(const Side *sides, int count, Climate *fields, const int *active) {
    __shared__ Noise tmp[initThreads];
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= count * 10)
        return;
    int k = (i % 10) / 2;
    int side = active[i / 10];
    auto root = randomFor(sides[side].seed);
    Rng rng{root.next(), root.next()};
    rng.add(salts[(k + 1) / 2]);
    if (i & 1) {
        rng.advance();
        rng.advance();
    }
    Rng r{rng.next(), rng.next()};
    r.add(octaves[k]);
    Noise &n = tmp[threadIdx.x];
    n.init(r, 0);
    fields[side].pair[k][i & 1] = n;
}

DEV float pairNoise(const Noise *f, float x, float z) {
    constexpr float stretch = 337.f / 331;
    return sample(f[0], x, z) + sample(f[1], x * stretch, z * stretch);
}

DEV bool coldDry(const Climate &c, int x, int z, bool strict = false) {
    // Leave room for large-coordinate rounding. Recheck with cubiomes.
    float u = x / 4096.f, v = z / 4096.f;
    float t = pairNoise(c.pair[0], u, v) * (1.5f * 32 / 63 * 15 / 12);
    if (t > (strict ? -.35f : -.23f))
        return false;
    float h = pairNoise(c.pair[1], 4 * u, 4 * v) + .5f * pairNoise(c.pair[2], 8 * u, 8 * v);
    if (h * (32.f / 63 * 10 / 9) > (strict ? -.285f : -.22f))
        return false;
    float e = pairNoise(c.pair[3], 2 * u, 2 * v) + .5f * pairNoise(c.pair[4], 4 * u, 4 * v);
    return fabsf(e * (16.f / 31 * 25 / 18) - .5f) < (strict ? .19f : .28f);
}

template <bool Main>
__global__ void prepare(const Rng *jumps, const Side *sides, int count, Field *fields) {
    __shared__ Noise tmp[initThreads];
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= count * levels)
        return;
    int k = i % levels;
    Side s = sides[i / levels];
    Rng r = jump(jumps, terrain(s.seed), (Main ? 39 : s.first) - k);
    auto &n = tmp[threadIdx.x];
    n.init(r, (Main ? float(scale * 1.6) : float(scale)) * (1 << k));
    fields[i / levels].n[k] = n;
}
#endif
