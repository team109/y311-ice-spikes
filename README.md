[![English](docs/english.svg)](README.md) [![简体中文](docs/chinese.svg)](README.zh-CN.md)

# Y311 Ice Spikes

Search for exceptionally tall ice spikes on snowy village tannery roofs in **Minecraft Java Edition 26.4**. A CUDA scanner finds promising columns. An optional Java verifier builds the village and generates the target chunk using the official server libraries.

## Confirmed example

| Seed | X | Highest packed ice Y | Z | Block above |
|---|---:|---:|---:|---|
| `3143662758199079` | 14144250 | 310 | −15338345 | Snow layer |

**Y311** is the upper face of the packed ice block at Y310. The snow layer is excluded. This column was confirmed in a newly generated default Overworld at chunk status `FULL`. The [record](examples/y311.csv) includes the village start chunk and template.

To inspect the spike, create a world using that seed and version, enable commands, then teleport above and slightly south of the column in spectator mode.

```text
/gamemode spectator
/tp @s 14144250.5 315 -15338333.5 180 20
```

### Verify without a GPU

Use Python 3.10+ and a full JDK 25. Make `java` and `javac` available through `JAVA_HOME` or `PATH`. Supply the official Java 26.4 server bundle as `server.jar`. Run all examples from the project root.

```sh
python3 verify/verify.py examples/y311.csv --bundle server.jar --column
```

The verifier reads only the seed, X and Z from this example and recalculates the result. Expect `top_y=310`, `display_y=311` and `hit=1`. The default threshold is an inclusive **block** Y of 310. Use `--player` or `--move` separately to compare chunk loading methods.

## Build and search

The scanner requires Linux, GNU Make, GCC/G++ with OpenMP, a CUDA toolkit with C++17 support and a compatible NVIDIA GPU. The build generates its own phase tables. No game files are needed for scanning.

```sh
make
./build/tannery --help
./build/tannery 3143662758199079 1 > candidates.txt
```

The default build targets the visible GPU using `-arch=native`. For cross-compilation, set the Make variable `ARCH` to a target supported by your CUDA compiler. Use the same setting on subsequent builds.

`START COUNT` covers the half-open interval `[START, START + COUNT)` of signed 64-bit seeds. Alternatively, `--seeds FILE` reads a seed from the first column of each row. The default goal is 311. Use `--threads` for CPU parallelism and reduce `--batch` if a queue exceeds capacity. Diagnostics go to stderr.

Each candidate row uses the following field order.

```text
seed x z roof H top ax az lift rot B248 S248 attempt
```

Here `roof` and `top` are predicted block heights, `H` is the spike height, and `ax az` is a possible road anchor. The roof offset is `lift`, `rot=-1` means unresolved rotation, and `B248 S248` are terrain estimates. The last field is the placement attempt. To generate each candidate directly, skipping the layout filter, run

```sh
python3 verify/verify.py candidates.txt --bundle server.jar --hits-only
```

### Stop at the first confirmed hit

```sh
python3 search.py 3143662758199079 1 --bundle server.jar --out runs/example
```

Choose a new output directory for every run. The launcher uses the first visible GPU by default. With `--devices`, pass a comma-separated list of CUDA identifiers. This sets visibility for each worker. The **total** count is split into adjacent ranges. A shared Java process checks the layouts, then a fresh world is generated for each match. The first confirmed column wins regardless of seed order.

- `hits.csv` contains `seed,x,packed_ice_y,z` and at most one data row.
- `done` contains `confirmed` or `exhausted`. Missing `done` means the run has no completed status.
- `scan-*.log` and `verify.log` contain diagnostics. Set `--markers N` for progress every N seeds per worker.

## Why this works

A road surface at Y253 can put the central snow block of `snowy_tannery_1` at Y259. A 52-block spike starting there reaches Y310. The four rotations place the possible road anchors three blocks away on each horizontal axis. In the example, the anchor is `(14144247, -15338342)`.

The scanner ranks noise phases, searches high terrain near village starts and filters climate and placement attempts. The layout pass checks the actual template and roof column before full generation. Ranking, restricted peak windows and approximate random draws for later attempts can miss valid seeds. Exhausting a range only describes this search strategy. A direct verification hit certifies the packed-ice height. Check the structure and template fields to establish the roof association.

## Development

- `make test` runs CPU reference checks and Python unit tests.
- `make test-gpu` also checks CUDA batching, input validation and the known Y311 seed.
- `src/` contains the scanner, `tools/` generates the tables, and `verify/` contains the Java and Python verification code.

[MIT license](LICENSE) · [Third-party notices](NOTICE.md) · [cubiomes license](third_party/cubiomes/LICENSE)
