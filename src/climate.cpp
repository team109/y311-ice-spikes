#include "climate.h"
#include "biomenoise.h"
#include <algorithm>
#include <limits>

namespace climate {
namespace {
// Seed changes are much more expensive than a single sample. Construct the
// independent noise tables lazily, and keep points grouped by seed per thread.
struct Noise {
    BiomeNoise bn;
    uint64_t key;
    bool valid = false;

    BiomeNoise &get(uint64_t seed, int kind = -1, int octaves = -1) {
        if (!valid || key != seed) {
            if (kind < 0) {
                if (!valid)
                    initBiomeNoise(&bn, MC_NEWEST);
                setBiomeSeed(&bn, seed, 0);
            } else {
                setClimateParaSeed(&bn, seed, 0, kind, octaves);
            }
            valid = true;
            key = seed;
        }
        return bn;
    }
};

// All knots of overworld/factor on the high-erosion branch have zero
// derivatives, so each Hermite segment reduces to a cubic smoothstep.
float ease(float lo, float hi, float x) {
    const float t = std::clamp((x - lo) / (hi - lo), 0.0f, 1.0f);
    return t * t * (3 - 2 * t);
}

float mix(float a, float b, float t) {
    return a + t * (b - a);
}

// Only E >= 0.35 is retained. The exceptionally low factor of 0.625
// occurs at E=0.45..0.55 and dominates the Y253 tail.
float factor(float c, float e, float folded, float w) {
    const float ridge = ease(-.90f, -.69f, folded) * ease(0, .10f, w);
    const float k = ridge * ease(.35f, .45f, e) * (1 - ease(.55f, .62f, e));
    const float low = mix(6.25f, .625f, k);
    const float mid = mix(5.47f, .625f, k);
    const float high = mix(5.08f, .625f, k);
    if (c <= -.15f)
        return mix(3.95f, low, ease(-.19f, -.15f, c));
    if (c <= -.10f)
        return mix(low, mid, ease(-.15f, -.10f, c));
    if (c <= .03f)
        return mix(mid, high, ease(-.10f, .03f, c));
    const float a = mix(6.30f, 4.69f, ease(-.20f, .20f, w));
    const float b = mix(a, 1.56f, ease(.45f, .70f, folded));
    const float d = mix(a, 1.37f, ease(-.70f, -.15f, folded));
    const float inland = mix(mix(b, d, ease(.40f, .45f, e)), 4.69f, ease(.55f, .58f, e));
    return mix(high, inland, ease(.03f, .06f, c));
}
} // namespace

thread_local Noise full;

bool ice(uint64_t seed, int x, int y, int z) {
    int ix, iy, iz;
    voronoiAccess3D(getVoronoiSHA(seed), x, y, z, &ix, &iy, &iz);
    return sampleBiomeNoise(&full.get(seed), nullptr, ix, iy, iz, nullptr, 0) == ice_spikes;
}

bool snowy(uint64_t seed, int cx, int cz, bool village) {
    auto &bn = full.get(seed);
    int b = sampleBiomeNoise(&bn, nullptr, cx >> 2, 62, cz >> 2, nullptr, 0);
    return b == snowy_plains || (!village && (b == snowy_taiga || b == snowy_slopes));
}

float score(uint64_t seed, int x, int z, float b248) {
    constexpr float reject = -std::numeric_limits<float>::infinity();
    auto &bn = full.get(seed);
    // Compute the shifted terrain contribution at every weighted corner
    // before interpolation. Depth at Y248 is -0.9375 plus overworld/offset.
    float s248 = b248;
    for (int dx = 0; dx <= 1; ++dx) {
        for (int dz = 0; dz <= 1; ++dz) {
            const int wx = dx ? x & 3 : 4 - (x & 3);
            const int wz = dz ? z & 3 : 4 - (z & 3);
            if (!wx || !wz)
                continue;
            float p[4];
            sampleNoiseParameters(&bn, (x >> 2) + dx, (z >> 2) + dz, p);
            if (p[1] < .35f)
                return reject;
            const float offset = getSpline(bn.sp, p) - .5037500262260437f;
            const float f = factor(p[0], p[1], p[2], p[3]);
            s248 += (wx * wz / 16.0f) * f * (offset - .9375f);
        }
    }
    return s248;
}
} // namespace climate
