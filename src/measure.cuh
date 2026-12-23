#pragma once
#include "villages.cuh"
#include "weight.h"
// Reference prefilter, for comparing terrain opportunity on the same seed ranges.
DEV float verticalCost(float y, float step) {
    float dy = y - floorf(y / step + 1e-7f) * step;
    return 1 - fade(y) * (1 - dy);
}

// At a high peak one of the two limits dominates. Rate each separately.
// Phases are shared by ALL horizontal cells of the octave. Prefer a strong
// upper lattice plane and small residual y after the sampler's y quantization.
__global__ void selectSides(i64 start, int dir, const i64 *list, int count, const Rng *lut,
                            float cut, Queue<Side> out) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= 2 * count)
        return;
    i64 seed = list ? list[i / 2] : start + dir * (i / 2);
    int k = 15 + 16 * (i & 1);
    Rng r = terrain(seed);
    Rng a = jump(lut, r, k);
    Rng b = jump(lut, r, k - 1);
    float x = b.origin() - 2 * a.origin();
    float y0 = frac(a.origin() + float(scale * 31));
    float y1 = frac(b.origin() + float(scale * 62));
    if (y0 < .70f || y0 > .88f || y1 < .775f)
        return;
    Rng c = jump(lut, r, k - 2), d = jump(lut, r, k - 3);
    c.advance();
    d.advance();
    float y2 = frac(c.origin() + float(scale * 124));
    float y3 = frac(d.origin() + float(scale * 248));
    if (y2 < .65f)
        return;
    float z = b.origin() - 2 * a.origin();
    float delta = y0 - .792f;
    float cost = 130 * delta * delta + 20 * verticalCost(y1, 2 * scale) +
                 10 * verticalCost(y2, 4 * scale) + 5 * verticalCost(y3, 8 * scale) +
                 .65f * __cosf(6.2831853f * z) - .15f * __cosf(6.2831853f * x);
    if (cost <= cut)
        out.push({seed, k});
}

__constant__ float cdf[3][161];
DEV float measureAt(int g, float b) {
    float a = fmaxf(0, fminf(160, (b - threshold(g) - .8f) * 400));
    int i = min(159, int(a));
    return lerp1(cdf[g - 251][i], cdf[g - 251][i + 1], a - i);
}
// Independent of the area score used by the selector. Integrate the
// 4x4 interpolation cells including the four rotated roof offsets.
__global__ void integrate(const Tile *tiles, const Side *sides, const Peak *peaks,
                          const Field *limit, const Field *m, int radius, float3 *result) {
    __shared__ float v[256];
    int i = blockIdx.x, t = threadIdx.x;
    Tile tile = tiles[i];
    int j = tile.peak;
    int x0 = __float2int_rn(tile.x), z0 = __float2int_rn(tile.z);
    int x = ((x0 - radius - 3) & ~3) + 4 * (t & 15), z = ((z0 - radius - 3) & ~3) + 4 * (t >> 4);
    v[t] = raw(limit[peaks[j].side], m[j], sides[j].first, x >> 2, z >> 2);
    __syncthreads();
    float a = 0, b = 0, c = 0;
    if ((t & 15) < 15 && t < 240) {
        for (int u = 0; u < 4; u++)
            for (int l = 0; l < 4; l++) {
                float h = lerp1(lerp1(v[t], v[t + 1], u * .25f),
                                lerp1(v[t + 16], v[t + 17], u * .25f), l * .25f);
                if (h < .994f)
                    continue;
                int dx = x + u - x0, dz = z + l - z0;
                float w = .25f * ((abs(dx + 3) <= radius) + (abs(dx - 3) <= radius)) *
                          ((abs(dz + 3) <= radius) + (abs(dz - 3) <= radius));
                float f = measureAt(252, h);
                a += w * fmaxf(0, measureAt(251, h) - f);
                float q = measureAt(253, h);
                b += w * fmaxf(0, f - q);
                c += w * q;
            }
    }
    for (int k = 16; k; k >>= 1) {
        c += __shfl_xor_sync(~0u, c, k);
        a += __shfl_xor_sync(~0u, a, k);
        b += __shfl_xor_sync(~0u, b, k);
    }
    if (!(t & 31)) {
        atomicAdd(&result->z, c);
        atomicAdd(&result->x, a);
        atomicAdd(&result->y, b);
    }
}
