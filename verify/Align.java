// Fast 26.4 layout pass for Y309+ tannery (+6) candidates from the CUDA search.
// Never treat a structure hit, or a later-attempt height prediction, as a record.
import java.io.*;
import java.nio.file.*;
import java.util.concurrent.atomic.LongAdder;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.*;
import net.minecraft.world.level.biome.*;
import net.minecraft.world.level.block.Mirror;
import net.minecraft.world.level.levelgen.*;
import net.minecraft.world.level.levelgen.structure.*;
import net.minecraft.world.level.levelgen.structure.pools.*;
import net.minecraft.world.level.levelgen.structure.templatesystem.StructureTemplate;
import net.minecraft.world.level.storage.LevelStorageSource;

public class Align {
    static final LongAdder centers = new LongAdder(), layouts = new LongAdder(),
                           matches = new LongAdder();

    static String test(Village264 v, String line, int goal, boolean control) {
        String[] f = line.strip().split("[,\\s]+");
        if (!control && f.length != 13)
            throw new IllegalArgumentException("Expected 13 CUDA fields");
        long seed = Long.parseLong(f[0]);
        int x = Integer.parseInt(f[1]), z = Integer.parseInt(f[2]);
        int h = control ? 52 : Integer.parseInt(f[4]), attempt =
                                                           control ? 0 : Integer.parseInt(f[12]);
        if (h < 1 || h > 52)
            throw new IllegalArgumentException("Bad spike height");
        var pos = v.placement.getPotentialStructureChunk(seed, 34 * Math.floorDiv(x + 72, 544),
                                                         34 * Math.floorDiv(z + 72, 544));
        if (Math.abs(x - 16 * pos.x()) > 70 || Math.abs(z - 16 * pos.z()) > 70)
            throw new IllegalArgumentException(
                "Expected a village start within 70 blocks of the target");
        return check(v, v.gen, seed, pos, x, z, h, attempt, goal, control);
    }
    static String check(Village264 v, net.minecraft.world.level.chunk.ChunkGenerator gen, long seed,
                        ChunkPos pos, int x, int z, int h, int attempt, int goal, boolean control) {
        v.setSeed(seed);
        var source = v.gen.getBiomeSource();
        var random = v.state.randomState();
        var ctx =
            new Structure.GenerationContext(v.regs, gen, source, v.climate, random, v.templates,
                                            seed, pos, v.height, v.village.biomes()::contains);
        var stub = v.village.findValidGenerationPoint(ctx).orElse(null);
        if (stub == null)
            return "";
        int cy = stub.position().getY();
        if (cy + 80 < goal - h + 3)
            return "";
        centers.increment();
        var m =
            new BiomeManager(source.createResolver(v.climate), BiomeManager.obfuscateSeed(seed));
        boolean possible = false;
        for (int i = 0; i < 4 && !possible; i++) {
            int ax = x + ((i & 1) == 0 ? 3 : -3), az = z + ((i & 2) == 0 ? 3 : -3);
            int y =
                gen.getFirstFreeHeight(ax, az, Heightmap.Types.WORLD_SURFACE_WG, v.height, random) +
                5;
            possible =
                y + h >= goal && y + 3 <= cy + 80 && m.getBiome(x, y + 1, z).is(Biomes.ICE_SPIKES);
        }
        if (!possible)
            return "";
        layouts.increment();
        var start = v.villages.tryGenerateStartInChunk(gen, v.regs, v.state, pos, v.height,
                                                       v.templates, Level.OVERWORLD, v.climate);
        if (start == null || start.getStructure() != v.village)
            return "";
        for (var piece : start.getPieces()) {
            if (!(piece instanceof PoolElementStructurePiece p) ||
                !(p.getElement() instanceof SinglePoolElement e))
                continue;
            var id = e.getTemplateLocation();
            if (id == null || !id.getPath().endsWith("snowy_tannery_1"))
                continue;
            var q =
                StructureTemplate
                    .transform(new BlockPos(2, 5, 7), Mirror.NONE, p.getRotation(), BlockPos.ZERO)
                    .offset(p.getPosition());
            if (x != q.getX() || z != q.getZ() || q.getY() + h < goal ||
                !m.getBiome(q.above()).is(Biomes.ICE_SPIKES))
                continue;
            var j = p.getJunctions().getFirst();
            matches.increment();
            return seed + "," + x + "," + z + "," + q.getY() + "," + j.getSourceX() + "," +
                j.getSourceZ() + "," + cy + "," + p.getRotation() + "," +
                (control ? "geometry_only,," : "cuda," + h + "," + attempt) + "\n";
        }
        return "";
    }
    public static void main(String[] args) throws Exception {
        int goal = Integer.parseInt(args[0]);
        boolean control = args[1].equals("geometry");
        var rows = Files.readAllLines(Path.of("rows"));
        long t = System.nanoTime();
        try (var data = Village264.load();
             var access =
                 LevelStorageSource.createDefault(Path.of("work")).validateAndCreateAccess("align");
             var out = new PrintWriter(Files.newBufferedWriter(Path.of("aligned.csv")))) {
            long begin = System.nanoTime();
            var local = ThreadLocal.withInitial(() -> {
                synchronized (access) {
                    return new Village264(data, access, 0);
                }
            });
            out.println("seed,x,z,roof,ax,az,first_free,rotation,mode,H,attempt");
            rows.parallelStream()
                .map(row -> test(local.get(), row, goal, control))
                .forEachOrdered(out::print);
            if (out.checkError())
                throw new IOException("Write failed");
            System.err.printf("rows=%d centers=%d layouts=%d matches=%d load_s=%.3f scan_s=%.3f%n",
                              rows.size(), centers.sum(), layouts.sum(), matches.sum(),
                              (begin - t) * 1e-9, (System.nanoTime() - begin) * 1e-9);
        }
        System.exit(0);
    }
}
