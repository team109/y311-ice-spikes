#include "../src/check.h"
#include <cassert>
#include <fstream>
#include <random>
int main() {
    std::ifstream f("tests/locations.txt");
    i64 s;
    int x, z, a, cx, cz, tx, tz, top, n = 0, nok = 0, pass = 0;
    auto jumps = jumpTables();
    while (f >> s >> x >> z >> a >> cx >> cz >> tx >> tz >> top) {
        auto v = village(s, x, z);
        assert(v.x == 16 * cx && v.z == 16 * cz);
        auto center = meeting(s, v.x, v.z);
        assert(center.x == tx && center.z == tz);
        Rng g = Decor(s).stream(s, x & ~15, z & ~15);
        for (int j = 1; j < a; j++) {
            g.advance();
            g.advance();
        }
        assert((x & 15) == int(g.next() >> 60));
        assert((z & 15) == int(g.next() >> 60));
        assert(tallest(g));
        n++;
        if (top < 251)
            continue;
        nok++;
        Field m, l;
        Candidate c{s, x, z, v.x, v.z, a, {}};
        for (int k : {15, 31}) {
            for (int j = 0; j < 8; j++) {
                m.n[j].init(jump(jumps.data(), terrain(s), 39 - j), float(scale * 1.6) * (1 << j));
                l.n[j].init(jump(jumps.data(), terrain(s), k - j), float(scale) * (1 << j));
            }
            for (int j = 0; j < 4; j++)
                c.b[j] = std::max(c.b[j], roadNoise(l, m, k, x + road(j / 2), z + road(j % 2)));
        }
        Result result;
        pass += evaluate(c, 309, result);
    }
    assert(n == 459 && nok == 50);
    int hits = 0;
    std::mt19937_64 random(1309);
    for (int i = 0; i < 5000000; i++) {
        Rng g = randomFor(random());
        bool test = tallest(g);
        int h = g.next() >> 62, cone = 7 + (g.next() >> 62);
        int rad = cone / 4 + (g.next() >> 63);
        if (rad > 1 && !bounded(g, 60))
            h += 10 + bounded(g, 30);
        assert(test == (h + cone == 52));
        hits += test;
    }
    printf("centers_rng=%d valid_high=%d cpu_tail=%d full_shape_comparisons=5000000 tall=%d\n", n,
           nok, pass, hits);
    assert(pass >= 45 && hits > 100);
}
