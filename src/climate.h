#pragma once
#include <cstdint>

namespace climate {
// S248 at the structure's anchor. Returns -infinity for rejected climates.
float score(std::uint64_t seed, int x, int z, float b248);
bool ice(std::uint64_t seed, int x, int y, int z);
bool snowy(std::uint64_t seed, int cx, int cz, bool village);
} // namespace climate
