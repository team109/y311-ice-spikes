#pragma once
#include "find.cuh"
#include "weather.cuh"
struct Raw {
    int peak, x, z, vx, vz, attempt;
};
struct Row {
    u64 salt;
    int origin, z;
};
// A peak is repeated at most 245 times on each axis. No world-sized lists.
// Pack the 22-bit chunk and the signed distance to the peak in a single int.
DEV int pack(int v, int x) {
    return v * 16 + 128 + x - v;
}
DEV int startOf(int p) {
    return (p >> 8) * 16;
}
DEV int centerOf(int p) {
    return startOf(p) + (p & 255) - 128;
}
constexpr int slices = 8;
template <int Mode>
__global__ void scatter(const Temp *temp, const Tile *tiles, const Side *sides,
                        const Climate *climate, Plan plan, Queue<Raw> out, int *overflow) {
    __shared__ Row rows[32];
    __shared__ int n, m, nt;
    __shared__ int eligible[Mode ? 512 : 1];
    __shared__ int2 near[1152], cold[192];
    int i = threadIdx.x, r = plan.radius, reach = plan.reach, window = r + reach;
    const Tile t = tiles[blockIdx.y];
    u64 seed = sides[t.peak].seed;
    if (!i)
        n = m = nt = 0;
    int j = blockIdx.x * 32 + i;
    if (i < 32 && j < copies) {
        int z = image(t.z, j - 122), a = region(z);
        rows[i] = {seed + saltZ(a), 544 * a, z};
    }
    int x = image(t.x, i - 122), a = region(x), base = 544 * a;
    auto salt = saltX(a);
    int count = min(32, copies - int(blockIdx.x) * 32);
    __syncthreads();
    if (i < copies && x - base >= -window && x - base <= 400 + window) {
#pragma unroll 4
        for (int k = 0; k < count; k++) {
            Row row = rows[k];
            u64 state = (salt + row.salt) ^ mul;
            // Rare bounded-nextInt retries are handled on the CPU for emitted rows.
            state = state * mul + 11;
            int vx = base + 16 * ((unsigned(state >> 17) & 0x7fffffffu) % 26);
            state = state * mul + 11;
            int vz = row.origin + 16 * ((unsigned(state >> 17) & 0x7fffffffu) % 26);
            if (abs(x - vx) <= window && abs(row.z - vz) <= window) {
                int p = atomicAdd(&n, 1);
                if (p < 1152)
                    near[p] = {pack(vx, x), pack(vz, row.z)};
            }
        }
    }
    __syncthreads();
    if constexpr (Mode) {
        for (int k = i; k < min(n, 1152); k += 256) {
            int2 u = near[k];
            float x = centerOf(u.x) / 4096.f, z = centerOf(u.y) / 4096.f;
            float a;
            if constexpr (Mode == 1)
                a = pairNoise(climate[t.peak].pair[0], x, z);
            else {
                constexpr float stretch = 337.f / 331;
                a = thermal(temp[t.peak].a[0], x, z) +
                    thermal(temp[t.peak].a[1], x * stretch, z * stretch);
            }
            if (a * (1.5f * 32 / 63 * 15 / 12) <= (Mode == 1 ? -.35f : -.344f)) {
                int p = atomicAdd(&nt, 1);
                if (p < 512)
                    eligible[p] = k;
            }
        }
        __syncthreads();
    }
    for (int k = i; k < (Mode ? min(nt, 512) : min(n, 1152)); k += 256) {
        int2 u = near[Mode ? eligible[k] : k];
        if constexpr (Mode) {
            if (!dryAndEroded(climate[t.peak], centerOf(u.x) / 4096.f, centerOf(u.y) / 4096.f))
                continue;
        } else if (!coldDry(climate[t.peak], centerOf(u.x), centerOf(u.y), true))
            continue;
        int p = atomicAdd(&m, 1);
        if (p < 192)
            cold[p] = u;
    }
    __syncthreads();
    if (!i && (n > 1152 || m > 192 || nt > 512))
        atomicAdd(overflow, 1);
    // Only enumerate the intersection of the peak window and the village.
    // Each neighboring chunk contributes at most three possible X/Z pairs.
    int width = (2 * r + 15) / 16 + 1;
    Decor dec(seed);
    for (int k = i; k < min(m, 192) * width * width; k += 256) {
        int2 u = cold[k / (width * width)];
        int px = centerOf(u.x), pz = centerOf(u.y), vx = startOf(u.x), vz = startOf(u.y);
        int bx = (max(px - r, vx - reach) & ~15) + 16 * (k % width);
        int bz = (max(pz - r, vz - reach) & ~15) + 16 * (k / width % width);
        if (bx > min(px + r, vx + reach) || bz > min(pz + r, vz + reach) || abs(bx) > border - 16 ||
            abs(bz) > border - 16)
            continue;
        Rng g = dec.stream(seed, bx, bz);
        for (int attempt = 1; attempt <= plan.tries; attempt++) {
            int fx = bx + int(g.next() >> 60), fz = bz + int(g.next() >> 60);
            if (abs(fx - px) > r || abs(fz - pz) > r || abs(fx - vx) > reach ||
                abs(fz - vz) > reach)
                continue;
            if (tallest(g))
                out.push({t.peak, fx, fz, vx, vz, attempt});
        }
    }
}
// A roof point has exactly four possible anchors. Direct evaluation here
// costs less than moving neighborhoods for all possible house types.
__global__ void roads(const Raw *input, int count, const Peak *peaks, const Side *sides,
                      const Field *limits, const Field *mainNoise, int goal,
                      Queue<Candidate> output) {
    int j = blockIdx.x * blockDim.x + threadIdx.x;
    if (j >= count)
        return;
    auto h = input[j];
    auto s = sides[h.peak];
    Candidate c{s.seed, h.x, h.z, h.vx, h.vz, h.attempt, {}};
    float best = 0;
#pragma unroll 1
    for (int a = 0; a < 4; a++) {
        c.b[a] = roadNoise(limits[peaks[h.peak].side], mainNoise[h.peak], s.first,
                           h.x + road(a / 2), h.z + road(a % 2));
        best = fmaxf(best, c.b[a]);
    }
    if (best >= threshold(goal - 58) + .808f)
        output.push(c);
}
