import java.io.*;
import java.nio.file.*;
import java.util.*;
import net.minecraft.SharedConstants;
import net.minecraft.commands.Commands;
import net.minecraft.core.*;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.resources.Identifier;
import net.minecraft.server.*;
import net.minecraft.server.packs.repository.ServerPacksSource;
import net.minecraft.server.packs.resources.CloseableResourceManager;
import net.minecraft.server.permissions.LevelBasedPermissionSet;
import net.minecraft.util.datafix.DataFixers;
import net.minecraft.world.level.*;
import net.minecraft.world.level.biome.Climate;
import net.minecraft.world.level.block.Mirror;
import net.minecraft.world.level.chunk.*;
import net.minecraft.world.level.dimension.LevelStem;
import net.minecraft.world.level.levelgen.*;
import net.minecraft.world.level.levelgen.densityfunction.SamplerContext;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import net.minecraft.world.level.levelgen.structure.*;
import net.minecraft.world.level.levelgen.structure.placement.RandomSpreadStructurePlacement;
import net.minecraft.world.level.levelgen.structure.pools.*;
import net.minecraft.world.level.levelgen.structure.templatesystem.*;
import net.minecraft.world.level.storage.LevelStorageSource;

// Vanilla layout only. No server, saved chunks, decoration or client.
public final class Village264 {
    record Loaded(CloseableResourceManager resources, RegistryAccess regs, ChunkGenerator gen)
        implements AutoCloseable {
        public void close() { resources.close(); }
    }
    static Loaded load() {
        SharedConstants.tryDetectVersion();
        var version = SharedConstants.getCurrentVersion();
        if (!version.stable() || !version.name().equals("26.4"))
            throw new IllegalArgumentException("Require release 26.4");
        Bootstrap.bootStrap();
        var packs = ServerPacksSource.createVanillaTrustedRepository();
        var init = new WorldLoader.InitConfig(
            new WorldLoader.PackConfig(packs, WorldDataConfiguration.DEFAULT, false, true),
            Commands.CommandSelection.DEDICATED, LevelBasedPermissionSet.OWNER);
        return WorldLoader
            .load(init,
                  context
                  -> {
                      var dims = WorldPresets.createNormalWorldDimensions(
                          context.datapackWorldRegistries());
                      var baked = dims.bake(
                          context.datapackDimensions().lookupOrThrow(Registries.LEVEL_STEM));
                      return new WorldLoader.DataLoadOutput<>(baked,
                                                              baked.dimensionsRegistryAccess());
                  },
                  (resources, reloadable, regs, dims)
                      -> new Loaded(
                          resources, regs.compositeAccess(),
                          dims.dimensions().getValueOrThrow(LevelStem.OVERWORLD).generator()),
                  Runnable::run, Runnable::run)
            .join();
    }

    record Roof(BlockPos pos, int lift) {}
    List<Roof> readRoof(Identifier id) {
        var tag = templates.get(id).orElseThrow().save(new CompoundTag());
        var palette = tag.getListOrEmpty("palette");
        if (palette.isEmpty())
            throw new IllegalStateException("No palette for " + id);
        var blocks = tag.getListOrEmpty("blocks");
        var top = new HashMap<Integer, Integer>();
        var snow = new ArrayList<BlockPos>();
        int entrance = -1;
        for (int i = 0; i < blocks.size(); i++) {
            var b = blocks.getCompoundOrEmpty(i);
            var p = b.getListOrEmpty("pos");
            int x = p.getIntOr(0, -1), y = p.getIntOr(1, -1), z = p.getIntOr(2, -1);
            var state = palette.getCompoundOrEmpty(b.getIntOr("state", -1));
            var name = state.getStringOr("id", "");
            if (name.equals("minecraft:jigsaw")) {
                var nbt = b.getCompoundOrEmpty("nbt");
                if (nbt.getStringOr("name", "").equals("minecraft:building_entrance"))
                    entrance = y;
                name = nbt.getStringOr("final_state", "minecraft:air");
            }
            if (name.equals("minecraft:air") || name.equals("minecraft:structure_void"))
                continue;
            top.merge(x << 16 | z, y, Math::max);
            if (name.equals("minecraft:snow_block"))
                snow.add(new BlockPos(x, y, z));
        }
        if (!snow.isEmpty() && entrance < 0)
            throw new IllegalStateException("No entrance for " + id);
        var results = new ArrayList<Roof>();
        for (var p : snow) {
            int lift = p.getY() - entrance + 1;
            if ((lift == 3 || lift == 4 || lift == 6) &&
                p.getY() == top.get(p.getX() << 16 | p.getZ()))
                results.add(new Roof(p, lift));
        }
        return results;
    }

    final RegistryAccess regs;
    final ChunkGenerator gen;
    final Structure village;
    final StructureSet villages;
    final RandomSpreadStructurePlacement placement;
    final StructureTemplateManager templates;
    final LevelHeightAccessor height = LevelHeightAccessor.create(-64, 384);
    final Map<Identifier, List<Roof>> roofs = new HashMap<>();
    final Map<ChunkPos, List<StructurePiece>> layouts = new HashMap<>();
    final int minRoof;
    long seed;
    ChunkGeneratorStructureState state;
    Climate.Sampler climate;
    int rows, starts, built, hits;

    Village264(Loaded data, LevelStorageSource.LevelStorageAccess access, int minRoof) {
        this.minRoof = minRoof;
        regs = data.regs;
        gen = data.gen;
        village = regs.lookupOrThrow(Registries.STRUCTURE)
                      .getValueOrThrow(BuiltinStructures.VILLAGE_SNOWY);
        villages = regs.lookupOrThrow(Registries.STRUCTURE_SET)
                       .getValueOrThrow(BuiltinStructureSets.VILLAGES);
        placement = (RandomSpreadStructurePlacement)villages.placement();
        templates = new StructureTemplateManager(data.resources, access, DataFixers.getDataFixer(),
                                                 regs.lookupOrThrow(Registries.BLOCK));
    }

    void setSeed(long s) {
        if (state != null && seed == s)
            return;
        seed = s;
        layouts.clear();
        var random =
            RandomState.createForGenerator(regs.lookupOrThrow(Registries.NOISE), seed, gen, height);
        climate = random.createClimateSampler(SamplerContext.builder().enableCaches().build());
        // A random-spread village never uses the dimension origin (spawn search).
        state = ChunkGeneratorStructureState.createForNormal(
            random, seed, new ChunkPos(0, 0), gen.getBiomeSource(),
            regs.lookupOrThrow(Registries.STRUCTURE_SET));
    }
    List<StructurePiece> layout(ChunkPos pos) {
        starts++;
        var ctx = new Structure.GenerationContext(regs, gen, gen.getBiomeSource(), climate,
                                                  state.randomState(), templates, seed, pos, height,
                                                  village.biomes()::contains);
        var stub = village.findValidGenerationPoint(ctx).orElse(null);
        if (stub == null || stub.position().getY() + 80 < minRoof)
            return List.of();
        // Include competition from the other four village types.
        var start = villages.tryGenerateStartInChunk(gen, regs, state, pos, height, templates,
                                                     Level.OVERWORLD, climate);
        if (start == null || start.getStructure() != village)
            return List.of();
        built++;
        return start.getPieces();
    }
    void query(long s, int x, int z, PrintWriter out) {
        rows++;
        int step = 16 * placement.spacing();
        // Center is at most 6 blocks from chunk origin. Enumerate both regions near a seam.
        for (int u = Math.floorDiv(x - 86, step); u <= Math.floorDiv(x + 86, step); u++)
            for (int v = Math.floorDiv(z - 86, step); v <= Math.floorDiv(z + 86, step); v++) {
                var c = placement.getPotentialStructureChunk(s, u * placement.spacing(),
                                                             v * placement.spacing());
                if (Math.abs(x - (c.x() << 4)) > 86 || Math.abs(z - (c.z() << 4)) > 86)
                    continue;
                setSeed(s);
                if (layouts.size() >= 128 && !layouts.containsKey(c))
                    layouts.clear();
                for (var piece : layouts.computeIfAbsent(c, this::layout)) {
                    if (!(piece instanceof PoolElementStructurePiece p) ||
                        !(p.getElement() instanceof SinglePoolElement e) ||
                        p.getJunctions().isEmpty())
                        continue;
                    var box = p.getBoundingBox();
                    if (!box.isInside(x, box.minY(), z) || box.maxY() < minRoof)
                        continue;
                    var id = e.getTemplateLocation();
                    if (id == null || !id.getPath().contains("/houses/"))
                        continue;
                    for (var r : roofs.computeIfAbsent(id, this::readRoof)) {
                        var q = StructureTemplate
                                    .transform(r.pos, Mirror.NONE, p.getRotation(), BlockPos.ZERO)
                                    .offset(p.getPosition());
                        if (q.getX() != x || q.getZ() != z || q.getY() < minRoof)
                            continue;
                        var j = p.getJunctions().getFirst();
                        out.println(seed + "," + x + "," + z + "," + q.getY() + "," + r.lift + "," +
                                    id.getPath() + "," + c.x() + "," + c.z() + "," +
                                    j.getSourceX() + "," + j.getSourceZ() + "," + p.getRotation());
                        hits++;
                    }
                }
            }
    }
    public static void main(String[] args) throws Exception {
        long t0 = System.nanoTime();
        try (var data = load(); var access = LevelStorageSource.createDefault(Path.of("work"))
                                                 .validateAndCreateAccess("templates");
             var in = Files.newBufferedReader(Path.of(args[0]));
             var out = new PrintWriter(Files.newBufferedWriter(Path.of(args[1])))) {
            var scan = new Village264(data, access, Integer.parseInt(args[2]));
            long t1 = System.nanoTime();
            out.println("seed,x,z,roof_y,lift,template,cx,cz,anchor_x,anchor_z,rotation");
            for (String row; (row = in.readLine()) != null;) {
                row = row.strip();
                if (row.isEmpty() || row.startsWith("#") || row.startsWith("seed"))
                    continue;
                var f = row.split("[,\\s]+", 4);
                long s = f[0].startsWith("-") ? Long.parseLong(f[0]) : Long.parseUnsignedLong(f[0]);
                scan.query(s, Integer.parseInt(f[1]), Integer.parseInt(f[2]), out);
                if (scan.rows % 100 == 0)
                    out.flush();
            }
            if (out.checkError())
                throw new IOException("CSV write failed");
            System.err.printf(
                "rows=%d starts=%d snowy_layouts=%d hits=%d load_s=%.3f scan_s=%.3f%n", scan.rows,
                scan.starts, scan.built, scan.hits, (t1 - t0) * 1e-9,
                (System.nanoTime() - t1) * 1e-9);
        }
        System.exit(0);
    }
}
