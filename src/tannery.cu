#include "measure.cuh"
#include "check.h"
#include <chrono>
#include <fstream>
#include <future>
#include <iostream>
#include <tuple>
#include <omp.h>
using namespace std;
using Clock = chrono::steady_clock;
double elapsed(Clock::time_point s) {
    return chrono::duration<double>(Clock::now() - s).count();
}
struct Options {
    Plan plan;
    i64 start = 0, count = 0, mark = 0;
    int batch = 2000000, weather = 1, workers = omp_get_max_threads();
    string file = "build/phase.bin";
    bool profile = false, measure = false;
    vector<i64> list;
};
i64 parseNumber(string s) {
    size_t n;
    i64 x = stoll(s, &n);
    if (n != s.size())
        throw invalid_argument("bad integer " + s);
    return x;
}
Options parse(int argc, char **argv) {
    if (argc < 3)
        throw invalid_argument("expected START COUNT or --seeds FILE");
    Options o;
    if (string(argv[1]) == "--seeds") {
        ifstream f(argv[2]);
        if (!f)
            throw invalid_argument("missing seed list");
        string line;
        while (getline(f, line)) {
            if (line.compare(0, 3, "\xef\xbb\xbf") == 0)
                line.erase(0, 3);
            auto i = line.find_first_not_of("\r \t");
            if (i == string::npos || line[i] == '#')
                continue;
            auto s = line.substr(i, line.find_first_of(" \t,\r", i) - i);
            if (s != "seed")
                o.list.push_back(parseNumber(s));
        }
        sort(o.list.begin(), o.list.end());
        o.list.erase(unique(o.list.begin(), o.list.end()), o.list.end());
        o.count = o.list.size();
    } else {
        o.start = parseNumber(argv[1]);
        o.count = parseNumber(argv[2]);
    }
    auto &p = o.plan;
    p.goal = 311;
    for (int i = 3; i < argc; i++) {
        string k = argv[i];
        if (k == "--goal" && i + 1 < argc) {
            i64 v = parseNumber(argv[i + 1]);
            if (v < 308 || v > 312)
                throw invalid_argument("goal must be 308 through 312");
            p.goal = int(v);
        }
        if (k == "--legacy")
            p.legacy = 1;
    }
    if (p.goal >= 310)
        p.peak = 1.16f, p.coarse = 1.08f, p.mass = 20, p.radius = 22, p.rank = 4.15f;
    // Tuned for road surfaces at Y253. Explicit flags below override this preset.
    if (p.goal == 311 && !p.legacy) {
        o.file = "build/phase95.bin";
        p.early = 2.5f;
        p.rank = 6;
        p.coarse = 1.11f;
        p.peak = 1.19f;
        p.mass = 2;
        p.radius = 13;
        p.reach = 38;
    }
    if (p.legacy)
        p.peak = 1.19f, p.coarse = 1.08f, p.mass = 100, p.reach = 45, p.radius = 18, p.rank = 2.2f,
        o.weather = 0;
    for (int i = 3; i < argc; i++) {
        string k = argv[i];
        if (k == "--profile") {
            o.profile = true;
            continue;
        }
        if (k == "--measure") {
            o.measure = true;
            continue;
        }
        if (k == "--legacy")
            continue;
        if (++i == argc)
            throw invalid_argument("missing value: " + k);
        string v = argv[i];
        auto number = [&](int high) {
            i64 n = parseNumber(v);
            if (n < 1 || n > high)
                throw invalid_argument("out of range: " + k);
            return int(n);
        };
        auto real = [&] {
            size_t j;
            float a = stof(v, &j);
            if (!isfinite(a) || j != v.size() || a < 0)
                throw invalid_argument("bad value: " + k);
            return a;
        };
        if (k == "--goal")
            continue;
        if (k == "--batch")
            o.batch = number(8000000);
        else if (k == "--weather")
            o.weather = number(3) - 1;
        else if (k == "--markers")
            o.mark = parseNumber(v);
        else if (k == "--threads")
            o.workers = number(INT32_MAX);
        else if (k == "--attempts")
            p.tries = number(3);
        else if (k == "--radius")
            p.radius = number(24);
        else if (k == "--reach")
            p.reach = number(70);
        else if (k == "--phase-file")
            o.file = v;
        else if (k == "--early")
            p.early = real();
        else if (k == "--rank")
            p.rank = real();
        else if (k == "--coarse")
            p.coarse = real();
        else if (k == "--peak")
            p.peak = real();
        else if (k == "--mass")
            p.mass = real();
        else if (k == "--band") {
            p.band = real();
            if (p.band > 1)
                throw invalid_argument("band > 1");
        } else
            throw invalid_argument("unknown option " + k);
    }
    if (o.mark < 0 || o.count <= 0 || o.start > INT64_MAX - (o.count - 1))
        throw invalid_argument("empty or overflowing range");
    if (p.reach + p.radius > 72)
        throw invalid_argument("reach + radius must be at most 72");
    return o;
}
void check(cudaError_t err) {
    if (err != cudaSuccess)
        throw runtime_error(cudaGetErrorString(err));
}
template <class T> struct Buffer {
    T *p;
    int cap;
    explicit Buffer(int n) : cap(n) { check(cudaMalloc(&p, sizeof(T) * n)); }
    ~Buffer() { cudaFree(p); }
    Buffer(const Buffer &) = delete;
    void put(const T *a, int n) { check(cudaMemcpy(p, a, sizeof(T) * n, cudaMemcpyHostToDevice)); }
    void clear(int n) { check(cudaMemset(p, 0, n * sizeof(T))); }
    T get(int i = 0) {
        T v;
        check(cudaMemcpy(&v, p + i, sizeof(T), cudaMemcpyDeviceToHost));
        return v;
    }
};
int blocks(int n, int b = 256) {
    return (n + b - 1) / b;
}
struct Search {
    Options &opt;
    Plan plan;
    static constexpr int NS = 98304, NK = 65536, NP = 3000000;
    Buffer<Rng> lut{40 * stride};
    Buffer<NarrowMap> map{stride};
    Buffer<p309::Table> table{1};
    Buffer<int> active{NK}, counts{9}, sizes{buckets309};
    int slots;
    Buffer<int> indices;
    Buffer<i64> list;
    Buffer<Side> sides{NS}, selected{NK};
    Buffer<Field> limits{NS}, mainNoise{NK};
    Buffer<Climate> weather{NK};
    Buffer<Temp> temperature{NK};
    Buffer<Patch> patches{NP};
    Buffer<Code> winners{NS};
    Buffer<Peak> peaks{NK};
    Buffer<Tile> tiles{25 * NK};
    Buffer<Raw> hits{1000000};
    Buffer<Candidate> candidates{500000};
    Buffer<float3> value{1};
    Clock::time_point stamp;
    double w251 = 0, w252 = 0, w253 = 0;
    long long found = 0, ntotal = 0, rawTotal = 0;
    Search(Options &o)
        : opt(o), plan(o.plan), slots(512 * blocks(o.batch, buckets309 * 256)),
          indices(slots * buckets309), list(o.list.empty() ? 1 : o.batch) {
        auto t = readTable(o.file);
        auto jumps = jumpTables();
        auto narrow = makeMap(jumps);
        table.put(&t, 1);
        lut.put(jumps.data(), int(jumps.size()));
        map.put(narrow.data(), int(narrow.size()));
        check(cudaMemcpyToSymbol(cdf, climateCDF, sizeof(climateCDF)));
    }
    template <class T> Queue<T> queue(Buffer<T> &b, int i) { return {b.p, counts.p + i, b.cap}; }
    void time(const char *name, int n) {
        if (!opt.profile)
            return;
        check(cudaDeviceSynchronize());
        fprintf(stderr, " %s=%d/%.3fms", name, n, 1000 * elapsed(stamp));
        stamp = Clock::now();
    }
    template <class T> int finish(Buffer<T> &b, int i, const char *name) {
        check(cudaGetLastError());
        int n = counts.get(i);
        if (n < 0 || n > b.cap)
            throw runtime_error(string(name) + " capacity exceeded, reduce --batch");
        time(name, n);
        return n;
    }
    future<void> pending;
    void flush() {
        if (pending.valid())
            pending.get();
    }
    void verify(vector<Candidate> in) {
        int n = int(in.size());
        vector<Result> v;
#pragma omp parallel for if (n > 24) schedule(static) num_threads(opt.workers)
        for (int i = 0; i < n; i++) {
            Result r;
            if (evaluate(in[i], plan.goal, r)) {
#pragma omp critical
                v.push_back(r);
            }
        }
        auto key = [](const Result &a) { return make_tuple(a.seed, a.x, a.z, a.attempt); };
        sort(v.begin(), v.end(), [&](auto a, auto b) { return key(a) < key(b); });
        for (size_t i = 0; i < v.size(); i++)
            if (!i || key(v[i]) != key(v[i - 1])) {
                printRow(v[i]);
                found++;
            }
        if (fflush(stdout) || ferror(stdout))
            throw runtime_error("write failed");
        time("cpu", int(v.size()));
    }
    void scan(i64 offset, int n) {
        stamp = Clock::now();
        counts.clear(9);
        auto start = opt.start + offset;
        auto input = opt.list.empty() ? nullptr : list.p;
        if (input)
            list.put(opt.list.data() + offset, n);
        if (plan.legacy) {
            selectSides<<<blocks(n * 2), 256>>>(start, 1, input, n, lut.p, plan.rank,
                                                queue(sides, 0));
        } else {
            sizes.clear(buckets309);
            early309<<<blocks(n), 256>>>(start, 1, input, n, map.p, table.p, plan.early, sizes.p,
                                         indices.p, slots);
            choose309<<<buckets309, 128>>>(start, 1, input, lut.p, table.p, plan.rank, sizes.p,
                                           indices.p, slots, queue(sides, 0));
        }
        int ns = finish(sides, 0, "sides");
        if (!ns)
            return;
        prepare<false>
            <<<blocks(ns * levels, initThreads), initThreads>>>(lut.p, sides.p, ns, limits.p);
        if (plan.goal == 311)
            anchors<true><<<ns, 256>>>(limits.p, plan, queue(patches, 1), counts.p + 7);
        else
            anchors<false><<<ns, 256>>>(limits.p, plan, queue(patches, 1), counts.p + 7);
        int np = finish(patches, 1, "anchors");
        if (counts.get(7))
            throw runtime_error("anchor overflow");
        if (!np)
            return;
        winners.clear(ns);
        if (plan.legacy)
            compete<16><<<np, 256>>>(limits.p, patches.p, plan, winners.p);
        else
            compete<8><<<np, 64>>>(limits.p, patches.p, plan, winners.p);
        keep<<<blocks(ns), 256>>>(sides.p, winners.p, ns, peaks.p, queue(selected, 2));
        int nk = finish(selected, 2, "peaks");
        if (!nk)
            return;
        prepare<true>
            <<<blocks(nk * levels, initThreads), initThreads>>>(lut.p, selected.p, nk, mainNoise.p);
        phases<<<nk, 256>>>(peaks.p, selected.p, limits.p, mainNoise.p, plan, queue(tiles, 3),
                            active.p, counts.p + 8);
        int nt = finish(tiles, 3, "tiles");
        if (!nt)
            return;
        ntotal += nt;
        if (opt.measure) {
            value.clear(1);
            integrate<<<nt, 256>>>(tiles.p, selected.p, peaks.p, limits.p, mainNoise.p, plan.radius,
                                   value.p);
            auto q = value.get();
            w251 += q.x;
            w252 += q.y;
            w253 += q.z;
            time("measure", nt);
        }
        int ncold = counts.get(8);
        prepareClimate<<<blocks(ncold * 10, initThreads), initThreads>>>(selected.p, ncold,
                                                                         weather.p, active.p);
        if (opt.weather == 2)
            slicesT<<<2 * ncold, 256>>>(weather.p, temperature.p, active.p);
        for (int i = 0; i < nt; i += 65535) {
            dim3 grid(slices, min(nt - i, 65535));
            auto q = queue(hits, 4);
            if (opt.weather == 2)
                scatter<2><<<grid, 256>>>(temperature.p, tiles.p + i, selected.p, weather.p, plan,
                                          q, counts.p + 7);
            else if (opt.weather == 1)
                scatter<1><<<grid, 256>>>(nullptr, tiles.p + i, selected.p, weather.p, plan, q,
                                          counts.p + 7);
            else
                scatter<0><<<grid, 256>>>(nullptr, tiles.p + i, selected.p, weather.p, plan, q,
                                          counts.p + 7);
        }
        int nh = finish(hits, 4, "H52");
        rawTotal += nh;
        if (counts.get(7))
            throw runtime_error("region overflow");
        if (!nh)
            return;
        roads<<<blocks(nh), 256>>>(hits.p, nh, peaks.p, selected.p, limits.p, mainNoise.p,
                                   plan.goal, queue(candidates, 5));
        int nc = finish(candidates, 5, "roads");
        if (nc) {
            vector<Candidate> in(nc);
            check(cudaMemcpy(in.data(), candidates.p, nc * sizeof(Candidate),
                             cudaMemcpyDeviceToHost));
            // One batch of CPU work may overlap the next GPU scan. Never
            // advance a marker until the previous results have reached stdout.
            flush();
            if (opt.profile || opt.workers == 1)
                verify(std::move(in));
            else
                pending = async(launch::async, &Search::verify, this, std::move(in));
        }
    }
};
int main(int argc, char **argv) try {
    if (argc == 2 && string(argv[1]) == "--help") {
        puts("tannery (START COUNT | --seeds FILE) [--goal 308..312, default 311] [--batch N] "
             "[--markers N] [--threads N]\n"
             "  [--radius R] [--reach R] [--attempts 1..3] [--profile] [--measure] [--legacy]\n"
             "  [--early X] [--rank X] [--coarse X] [--peak X] [--mass X] [--band 0..1] "
             "[--phase-file FILE] [--weather 1..3]\n"
             "seed x z roof H top ax az lift rot B248 S248 attempt   (predictions only)");
        return 0;
    }
    auto opt = parse(argc, argv);
    Search s(opt);
    auto ready = Clock::now();
    for (i64 done = 0; done < opt.count;) {
        int n = int(min<i64>(opt.batch, opt.count - done));
        if (opt.mark)
            n = int(min<i64>(n, opt.mark - done % opt.mark));
        s.scan(done, n);
        done += n;
        bool boundary = opt.mark && done % opt.mark == 0;
        if (boundary || done == opt.count || opt.profile)
            s.flush();
        if (boundary && (printf("# done %lld\n", (long long)done) < 0 || fflush(stdout)))
            throw runtime_error("marker write failed");
        if (opt.profile || done == opt.count || boundary) {
            double t = elapsed(ready);
            fprintf(stderr,
                    " scanned=%lld tiles=%lld h52=%lld candidates=%lld w251=%.8g w252=%.8g "
                    "w253=%.8g scan_s=%.5f Mseed/s=%.3f\n",
                    (long long)done, s.ntotal, s.rawTotal, s.found, s.w251, s.w252, s.w253, t,
                    done / t / 1e6);
        }
    }
    return 0;
} catch (const exception &ex) {
    fprintf(stderr, "error: %s\n", ex.what());
    return 1;
}
