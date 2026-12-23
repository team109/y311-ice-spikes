#pragma once
#include "noise.cuh"
// At fixed Y collapse the first two dependent permutation reads into four
// bytes per X lattice column. Store gradients as signed byte triples to
// evaluate each dot product with one integer dp4a on Ada.
struct Slice {
    u32 index[256], gradient[256];
    float x, z, fy;
    int y;
};
struct Temp {
    Slice a[2];
};
__global__ void slicesT(const Climate *climate, Temp *t, const int *active) {
    int k = active[blockIdx.x / 2], j = blockIdx.x & 1, i = threadIdx.x;
    const Noise &p = climate[k].pair[0][j];
    Slice &a = t[k].a[j];
    int u = p.at(i) + p.iy, v = p.at(i + 1) + p.iy;
    a.index[i] =
        u32(p.at(u)) | (u32(p.at(u + 1)) << 8) | (u32(p.at(v)) << 16) | (u32(p.at(v + 1)) << 24);
    int g = p.at(i);
    a.gradient[i] = u32(uint8_t(int(dot3(g, 1, 0, 0)))) |
                    (u32(uint8_t(int(dot3(g, 0, 1, 0)))) << 8) |
                    (u32(uint8_t(int(dot3(g, 0, 0, 1)))) << 16);
    if (!i) {
        a.x = p.x;
        a.z = p.z;
        a.fy = p.fy;
        a.y = __float2int_rn(127 * p.dy);
    }
}
DEV float thermal(const Slice &s, float x, float z) {
    x += s.x;
    z += s.z;
    int ix = __float2int_rd(x), iz = __float2int_rd(z);
    x -= ix;
    z -= iz;
    u32 a = s.index[ix & 255];
    int qx = __float2int_rn(x * 127), qz = __float2int_rn(z * 127);
    float f = fade(x), g = fade(z), v[4];
#pragma unroll
    for (int j = 0; j < 4; j++) {
        int p = (a >> (j * 8)) + iz;
        int xy = ((qx - (j >> 1) * 127) & 255) | (((s.y - (j & 1) * 127) & 255) << 8);
        int lo = __dp4a(int(s.gradient[p & 255]), xy | (qz << 16), 0);
        int hi = __dp4a(int(s.gradient[(p + 1) & 255]), xy | (((qz - 127) & 255) << 16), 0);
        v[j] = lerp1(float(lo), float(hi), g);
    }
    return lerp1(lerp1(v[0], v[2], f), lerp1(v[1], v[3], f), s.fy) * (1.f / 127);
}
DEV bool dryAndEroded(const Climate &c, float u, float v) {
    float h = pairNoise(c.pair[1], 4 * u, 4 * v) + .5f * pairNoise(c.pair[2], 8 * u, 8 * v);
    if (h * (32.f / 63 * 10 / 9) > -.285f)
        return false;
    float e = pairNoise(c.pair[3], 2 * u, 2 * v) + .5f * pairNoise(c.pair[4], 4 * u, 4 * v);
    return fabsf(e * (16.f / 31 * 25 / 18) - .5f) < .19f;
}
