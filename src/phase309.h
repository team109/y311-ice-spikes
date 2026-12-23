#pragma once
// Precomputed once on the CPU. Y-only log likelihoods and the correction
// for two successive pairs of horizontal origin differences on the torus.
#include <cmath>
#include <cstdint>
#ifdef __CUDACC__
#define PH309 __host__ __device__ __forceinline__
#else
#define PH309 inline
#endif
namespace p309 {
constexpr int n = 1024, cells = 32, half = cells / 2, classes = 16;
struct Table {
    float vertical[6][n];
    float offset[2][classes][half + 1][half + 1];
    float coarse[64][64];
};
PH309 int bin(float f) {
    int i = int(f * n);
    return i < 0 ? 0 : i >= n ? n - 1 : i;
}
PH309 int torus(float f) {
    return int(fabsf(f - nearbyintf(f)) * cells + .5f);
}
PH309 float score(const Table &t, const float *y, float x1, float z1, float x2, float z2) {
    int a = bin(y[0]), b = bin(y[1]);
    float s = t.vertical[0][a] + t.vertical[1][b];
    for (int j = 2; j < 6; j++)
        s += t.vertical[j][bin(y[j])];
    return s + t.offset[0][a / (n / classes)][torus(x1)][torus(z1)] +
           t.offset[1][b / (n / classes)][torus(x2)][torus(z2)];
}
// Linear projection of RNG state at the Y draw, keeping 5+5+6 bits.
// Offsets include the mean carry of the omitted bits.
PH309 unsigned narrow(uint64_t a, uint64_t b) {
    return unsigned((a >> 51) & 31) | unsigned((a >> 34) & 31) << 5 |
           unsigned((b >> 33) & 63) << 10;
}
PH309 int index(unsigned p, int layer) {
    return (2 * (p & 31) + ((p >> 4) & 62) + ((p >> 10) & 63) +
            int(64 * 31 * (684.412 / 32768) * (1 << layer) + 3)) &
           63;
}
} // namespace p309
#undef PH309
