// XZ marginal of an exponentially tilted octave. Integrate out the eight
// gradient labels analytically and retain horizontal alignment information.
#include "../src/phase309.h"
#include <vector>
#include <cstdio>
#include <cstdlib>
#include <algorithm>
namespace p309 {
double fade(double x) {
    return x * x * x * (10 + x * (6 * x - 15));
}
double mgf(int j, double theta, double y, double x, double z) {
    double f = 684.412 / 32768 * (1 << j), dy = y - f * std::min(31, int(y / f + 1e-7));
    double fx = fade(x), fy = fade(y), fz = fade(z), m = 1;
    for (int i = 0; i < 8; i++) {
        int u = i >> 2, v = i >> 1 & 1, k = i & 1;
        double t = theta / (2 << j) * (u ? fx : 1 - fx) * (v ? fy : 1 - fy) * (k ? fz : 1 - fz);
        double X = exp(t * (x - u)), Y = exp(t * (dy - v)), Z = exp(t * (z - k));
        double px = X + 1 / X, py = Y + 1 / Y, pz = Z + 1 / Z;
        m *= (px * (py + pz + Y) + pz * (py + 1 / Y)) / 16;
    }
    return m;
}
void init(Table &tab, double theta) {
    constexpr int c = cells;
    static double horizontal[2][c][c], folded[2][classes][c][c];
#pragma omp parallel for
    for (int j = 0; j < 6; j++) {
        double per[n]{}, total = 0;
        for (int i = 0; i < n; i++) {
            double y = (i + .5) / n;
            for (int u = 0; u < half; u++)
                for (int v = 0; v < half; v++) {
                    double m = mgf(j, theta, y, (u + .5) / c, (v + .5) / c);
                    per[i] += m * 4;
                    if (j == 1 || j == 2)
                        for (int x : {u, c - 1 - u})
                            for (int z : {v, c - 1 - v})
                                horizontal[j - 1][x][z] += m;
                }
            total += per[i];
            if (j < 2) {
                auto &a = folded[j][i / (n / classes)];
                for (int u = 0; u < c; u++)
                    for (int v = 0; v < c; v++) {
                        double m = mgf(j, theta, y, (u + .5) / (2 * c), (v + .5) / (2 * c));
                        for (int x : {u, c - 1 - u})
                            for (int z : {v, c - 1 - v})
                                a[x][z] += m;
                    }
            }
        }
        for (int i = 0; i < n; i++)
            tab.vertical[j][i] = log(per[i] * n / total);
    }
    for (int j = 0; j < 2; j++)
        for (int k = 0; k < classes; k++) {
            auto &a = folded[j][k];
            auto &b = horizontal[j];
            double sa = 0, sb = 0;
            for (int u = 0; u < c; u++)
                for (int v = 0; v < c; v++) {
                    sa += a[u][v];
                    sb += b[u][v];
                }
            for (int i = 0; i <= half; i++)
                for (int l = 0; l <= half; l++) {
                    double w = 0;
                    for (int u = 0; u < c; u++)
                        for (int v = 0; v < c; v++)
                            w += a[u][v] * b[(u + i) % c][(v + l) % c];
                    tab.offset[j][k][i][l] = log(w * c * c / (sa * sb));
                }
        }
    double low[2][64]{};
    for (int j = 0; j < 2; j++)
        for (int k = 0; k < 64; k++) {
            double d = 64 * 31 * 684.412 / 32768 * (1 << j);
            double avg = 0;
            for (int u = 0; u < 32; u++)
                for (int v = 0; v < 32; v++)
                    for (int z = 0; z < 32; z++) {
                        double key = k + d - int(d + 3) + (2 * u + 2 * v + z + 2.5) / 32.;
                        avg += exp(tab.vertical[j][int(floor(key * n / 64)) & (n - 1)]);
                    }
            low[j][k] = log(avg / 32768);
        }
    for (int i = 0; i < 64; i++)
        for (int k = 0; k < 64; k++)
            tab.coarse[i][k] = low[0][i] + low[1][k];
}
} // namespace p309
int main(int argc, char **argv) {
    p309::Table t{};
    double theta = argc > 1 ? atof(argv[1]) : 95.;
    p309::init(t, theta);
    auto f = fopen(argc > 2 ? argv[2] : "build/phase95.bin", "wb");
    if (!f || fwrite(&t, sizeof t, 1, f) != 1)
        return 1;
    if (fclose(f) != 0)
        return 1;
    printf("theta=%g size=%zu\n", theta, sizeof t);
}
