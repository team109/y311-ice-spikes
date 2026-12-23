#pragma once
#include "core.cuh"
template <class T> struct Queue {
    T *data;
    int *size;
    int capacity;

    DEV void push(T v) const {
        int i = atomicAdd(size, 1);
        if (u32(i) < u32(capacity))
            data[i] = v;
    }
};

constexpr int buckets309 = 2048;
// 2 limits per seed, 16 byte lookups total. Divide the write counters so
// unrelated blocks need not serialize on one address.
__global__ void early309(i64 start, int dir, const i64 *list, int n, const NarrowMap *map,
                         const p309::Table *t, float cut, int *sizes, int *dst, int per) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= n)
        return;
    i64 seed = list ? list[i] : start + dir * i;
    auto pair = coarsePair(map, terrain(seed));
    int id = blockIdx.x & (buckets309 - 1);
#pragma unroll
    for (int k = 0; k < 2; k++) {
        if (coarse309(t, k ? pair.hi : pair.lo) < cut)
            continue;
        int slot = atomicAdd(sizes + id, 1);
        if (slot < per)
            dst[id * per + slot] = 2 * i + k;
    }
}
__global__ void choose309(i64 start, int dir, const i64 *list, const Rng *lut, const p309::Table *t,
                          float cut, const int *sizes, const int *src, int per, Queue<Side> out) {
    int n = sizes[blockIdx.x];
    if (n > per) {
        if (!threadIdx.x)
            atomicMax(out.size, out.capacity + 1);
        return;
    }
    for (int j = threadIdx.x; j < n; j += blockDim.x) {
        int p = src[blockIdx.x * per + j], i = p / 2, k = 15 + 16 * (p & 1);
        i64 seed = list ? list[i] : start + dir * i;
        if (rank309(lut, t, terrain(seed), k) >= cut)
            out.push({seed, k});
    }
}

using Code = unsigned long long;
struct Patch {
    int side;
    float x, z;
};
// Anchor coordinates are half-integers in the first octave. In the
// second, all probes have the same fractional X/Z. Precompute the two Z
// endpoints of each of four XY corners, then reuse them across all probes.
struct ProbeTable {
    float values[4][256];
    int x0, z0;
    DEV void init(const Noise *n, int i) {
        float x = n[1].x - 2 * n[0].x, z = n[1].z - 2 * n[0].z;
        if (!i) {
            x0 = __float2int_rd(x);
            z0 = __float2int_rd(z);
        }
        x = frac(x);
        z = frac(z);
        float fx = fade(x), fz = fade(z);
#pragma unroll
        for (int k = 0; k < 4; k++) {
            float w = (k & 2 ? fx : 1 - fx) * (k & 1 ? n[1].fy : 1 - n[1].fy);
            values[k][i] = w * strip(n[1], i, x - (k >> 1), n[1].dy - (k & 1), z, fz);
        }
    }
    DEV int4 column(const Noise &b, int ix) const {
        int l = b.at(ix + x0) + b.iy, r = b.at(ix + x0 + 1) + b.iy;
        return {b.at(l) + z0, b.at(l + 1) + z0, b.at(r) + z0, b.at(r + 1) + z0};
    }
    DEV float at(int4 a, int iz) const {
        return (values[0][uint8_t(a.x + iz)] + values[1][uint8_t(a.y + iz)]) +
               (values[2][uint8_t(a.z + iz)] + values[3][uint8_t(a.w + iz)]);
    }
};
struct Probes {
    int count;
    u32 p[4096];
    DEV void add(const Noise *n, const ProbeTable &tab, int4 col, float x, float z, float floor,
                 bool quick) {
        if (quick) {
            if (tab.at(col, int(2 * z)) < floor - .0005f)
                return;
        } else if (sample(n[1], (x - n[0].x) * 2, (z - n[0].z) * 2) < floor)
            return;
        int j = atomicAdd(&count, 1);
        if (j < 4096)
            p[j] = (u32(2 * x) << 16) | u32(2 * z);
    }
};
// Invert a permutation row for every inward upper-plane edge. Also keep
// cells whose four corners favor a central rather than an edge maximum.
template <bool quick>
__global__ void anchors(const Field *fields, Plan plan, Queue<Patch> out, int *spill) {
    __shared__ Noise n[3];
    __shared__ int nz, zs[32], nx, xs[16];
    __shared__ Probes a;
    __shared__ ProbeTable tab;
    int i = threadIdx.x;
    if (i < 3)
        n[i] = fields[blockIdx.x].n[i];
    if (!i)
        nz = nx = a.count = 0;
    __syncthreads();
    if (quick)
        tab.init(n, i);
    auto &p = n[0];
    int g = p.at(i);
    if (upZ(g) && downZ(p.at(i + 1)))
        zs[atomicAdd(&nz, 1)] = i;
    if ((g & 15) == 2)
        xs[atomicAdd(&nx, 1)] = i;
    __syncthreads();
    int left = p.top(i), right = p.top(i + 1);
    int4 edge{}, middle{};
    if (quick) {
        edge = tab.column(n[1], 2 * i);
        middle = tab.column(n[1], 2 * i + 1);
    }
    float floor = plan.legacy ? .63f : .57f;
    for (int j = 0; j < nz; j++)
        a.add(n, tab, edge, i, uint8_t(zs[j] - left) + .5f, floor, quick);
#pragma unroll 1
    for (int j = 0; j < 16; j++) {
        int z = uint8_t(xs[j] - left);
        if ((p.at(right + z) & 15) == 3)
            a.add(n, tab, middle, i + .5f, z, floor, quick);
    }
    for (int j = 0; j < nz + 32; j++) {
        int z = uint8_t((j < nz ? zs[j] : xs[(j - nz) / 2] - ((j - nz) & 1)) - left);
        int l = p.at(left + z) & 15, r = p.at(right + z) & 15;
        int b = p.at(left + z + 1) & 15, d = p.at(right + z + 1) & 15;
        if ((l == 2 || upZ(l)) && (b == 2 || downZ(b)) && (r == 3 || upZ(r)) &&
            (d == 3 || downZ(d)) && !(l == 2 && b == 2 && j >= nz && ((j - nz) & 1)))
            a.add(n, tab, middle, i + .5f, z + .5f, floor, quick);
    }
    __syncthreads();
    if (!i && a.count > 4096)
        atomicAdd(spill, 1);
    for (int j = i; j < min(a.count, 4096) * 9; j += 256) {
        u32 v = a.p[j / 9];
        float x = (v >> 16) * .5f - n[0].x + (j % 3 - 1) * .105f,
              z = (v & 65535) * .5f - n[0].z + (j / 3 % 3 - 1) * .105f;
        float h = .5f * sample(n[0], x, z) + .25f * sample(n[1], 2 * x, 2 * z);
        if (h < (plan.legacy ? .882f : .825f))
            continue;
        if (h + .125f * sample(n[2], 4 * x, 4 * z) >= plan.coarse)
            out.push({int(blockIdx.x), x, z});
    }
}
// Each patch competes by usable *area*. Compact directly to one winning
// neighborhood per side, independent of the order of candidate arrival.
template <int W>
__global__ void compete(const Field *f, const Patch *patches, Plan plan, Code *winners) {
    auto patch = patches[blockIdx.x];
    int t = threadIdx.x;
    float x = patch.x + (t % W - (W - 1) * .5f) * float(scale);
    float z = patch.z + (t / W - (W - 1) * .5f) * float(scale);
    float h = field(f[patch.side], x, z);
    if (W == 16) {
        if (h >= plan.peak) {
            u32 a = __float2int_rn(x * 256) & 65535, b = __float2int_rn(z * 256) & 65535;
            atomicMax(winners + patch.side, (Code(__float_as_uint(h)) << 32) | (a << 16) | b);
        }
        return;
    }
    float area = meritAt(h, plan);
    float peak = h;
    for (int j = 16; j; j >>= 1) {
        area += __shfl_xor_sync(~0u, area, j);
        peak = fmaxf(peak, __shfl_xor_sync(~0u, peak, j));
    }
    __shared__ float2 other;
    if (t == 32)
        other = {area, peak};
    __syncthreads();
    if (!t && fmaxf(peak, other.y) >= plan.peak) {
        u32 x0 = __float2int_rn(patch.x * 256) & 65535, z0 = __float2int_rn(patch.z * 256) & 65535;
        // Discard patches whose total merit cannot reach the phase cut even
        // with perfect main-noise alignment. Leave margin for coordinate rounding.
        if (plan.goal == 311 && area + other.x < plan.mass * .80f)
            return;
        float merit = area + other.x + 4 * fmaxf(peak, other.y);
        atomicMax(winners + patch.side, (Code(__float_as_uint(merit)) << 32) | (x0 << 16) | z0);
    }
}
__global__ void keep(const Side *src, const Code *best, int n, Peak *peaks, Queue<Side> dst) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= n || !best[i])
        return;
    int j = atomicAdd(dst.size, 1);
    if (j >= dst.capacity)
        return;
    u32 v = u32(best[i]);
    dst.data[j] = src[i];
    peaks[j] = {i, (v >> 16) * (1.f / 256), (v & 65535) * (1.f / 256)};
}
// All 25 possible main-noise alignments reuse the same limit samples.
// Select the center of mass rather than displacing the search to a sharp summit.
__global__ void phases(const Peak *peaks, const Side *sides, const Field *limits,
                       const Field *mainNoise, Plan plan, Queue<Tile> out, int *active,
                       int *activeCount) {
    __shared__ float base[64];
    __shared__ float4 part[50];
    int i = blockIdx.x, tid = threadIdx.x, t = tid % 64;
    auto p = peaks[i];
    float x = p.x + (t % 8 - 3.5f) * float(scale), z = p.z + (t / 8 - 3.5f) * float(scale);
    if (tid < 64)
        base[t] = field(limits[p.side], x, z);
    __syncthreads();
    for (int j = tid / 64; j < 25; j += blockDim.x / 64) {
        float v = base[t];
        if (v < (plan.legacy ? 1.12f : .84f + threshold(plan.goal - 58)) ||
            phase(mainNoise[i], x * 3.2f + (j % 5 - 2) * 51.2f, z * 3.2f + (j / 5 - 2) * 51.2f,
                  sides[i].first) < 8)
            v = 0;
        float w = plan.legacy ? sqr(fmaxf(0, (v - 1.12f) * 100)) : meritAt(v, plan);
        float sx = w * (t % 8 - 3.5f), sz = w * (t / 8 - 3.5f);
        u32 high = (__float_as_uint(v) & ~63u) | t;
        for (int k = 16; k; k >>= 1) {
            sx += __shfl_xor_sync(~0u, sx, k);
            sz += __shfl_xor_sync(~0u, sz, k);
            w += __shfl_xor_sync(~0u, w, k);
            high = max(high, __shfl_xor_sync(~0u, high, k));
        }
        if (!(t & 31))
            part[j * 2 + t / 32] = {sx, sz, w, __uint_as_float(high)};
    }
    __syncthreads();
    if (tid >= 32)
        return;
    bool used = tid < 25 && (part[2 * tid].z + part[2 * tid + 1].z) > 0 &&
                (part[2 * tid].z + part[2 * tid + 1].z) >= plan.mass;
    unsigned mask = __ballot_sync(0xffffffff, used);
    if (!tid && mask)
        active[atomicAdd(activeCount, 1)] = i;
    if (!used)
        return;
    auto a = part[2 * tid], b = part[2 * tid + 1];
    float weight = a.z + b.z;
    if (weight <= 0 || weight < plan.mass)
        return;
    int k = max(__float_as_uint(a.w), __float_as_uint(b.w)) & 63;
    float dx = plan.legacy ? k % 8 - 3.5f : (a.x + b.x) / weight;
    float dz = plan.legacy ? k / 8 - 3.5f : (a.y + b.y) / weight;
    out.push({i, phaseOrigin(p.x + dx * float(scale), tid % 5 - 2),
              phaseOrigin(p.z + dz * float(scale), tid / 5 - 2)});
}
