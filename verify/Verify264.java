import java.nio.file.*;
import java.util.*;
import com.mojang.authlib.GameProfile;
import net.minecraft.SharedConstants;
import net.minecraft.commands.Commands;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.GameTestServer;
import net.minecraft.network.Connection;
import net.minecraft.network.protocol.PacketFlow;
import net.minecraft.server.*;
import net.minecraft.server.level.*;
import net.minecraft.server.network.*;
import net.minecraft.server.packs.repository.ServerPacksSource;
import net.minecraft.server.permissions.LevelBasedPermissionSet;
import net.minecraft.world.level.*;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.chunk.ChunkAccess;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import net.minecraft.world.level.levelgen.*;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import net.minecraft.world.level.levelgen.structure.*;
import net.minecraft.world.level.levelgen.structure.pools.SinglePoolElement;
import net.minecraft.world.level.levelgen.structure.templatesystem.*;
import net.minecraft.world.level.storage.*;

// Mojang 26.4 in-process test server. No network listener or manual world edits.
public final class Verify264 {
    static GameTestServer open(long seed) throws Exception {
        var root = Files.createTempDirectory(Path.of("."), "seed-");
        var access = LevelStorageSource.createDefault(root).validateAndCreateAccess("world");
        var packs = ServerPacksSource.createVanillaTrustedRepository();
        var config = WorldDataConfiguration.DEFAULT;
        var init = new WorldLoader.InitConfig(
            new WorldLoader.PackConfig(packs, config, false, true),
            Commands.CommandSelection.DEDICATED, LevelBasedPermissionSet.OWNER);
        WorldStem stem =
            WorldLoader
                .load(
                    init,
                    ctx
                    -> {
                        var dims =
                            WorldPresets.createNormalWorldDimensions(ctx.datapackWorldRegistries());
                        var baked = dims.bake(
                            ctx.datapackDimensions().lookupOrThrow(Registries.LEVEL_STEM));
                        var settings = new LevelSettings("Check", GameType.CREATIVE,
                                                         LevelSettings.DifficultySettings.DEFAULT,
                                                         true, config);
                        var data = new PrimaryLevelData(settings, baked.specialWorldProperty(),
                                                        baked.lifecycle());
                        data.setInitialized(true); // Skip searching for a player spawn far from the
                                                   // requested columns.
                        var world = new LevelDataAndDimensions.WorldDataAndGenSettings(
                            data, new WorldGenSettings(new WorldOptions(seed, true, false), dims));
                        return new WorldLoader.DataLoadOutput<>(world,
                                                                baked.dimensionsRegistryAccess());
                    },
                    WorldStem::new, Runnable::run, Runnable::run)
                .join();
        var ctor = GameTestServer.class.getDeclaredConstructors()[0];
        ctor.setAccessible(true);
        var server = (GameTestServer)ctor.newInstance(Thread.currentThread(), access, packs, stem,
                                                      Optional.empty(), false, 1);
        var initServer = GameTestServer.class.getDeclaredMethod("initServer");
        initServer.setAccessible(true);
        if (!(boolean)initServer.invoke(server) || server.overworld().getSeed() != seed)
            throw new IllegalStateException("World initialization failed");
        return server;
    }

    // Locate the template in X/Z only. Its original snow block may have become packed ice.
    static String structure(ServerLevel w, ChunkAccess ch, int x, int z) {
        var registry = w.registryAccess().lookupOrThrow(Registries.STRUCTURE);
        for (var ref : ch.getAllReferences().entrySet()) {
            String id = registry.getKey(ref.getKey()).getPath();
            if (!id.equals("igloo") && !id.equals("village_snowy"))
                continue;
            for (long key : ref.getValue()) {
                int cx = (int)key, cz = (int)(key >> 32);
                var origin = w.getChunk(cx, cz, ChunkStatus.STRUCTURE_STARTS, true);
                var start = origin.getStartForStructure(ref.getKey());
                if (start == null)
                    continue;
                for (var piece : start.getPieces()) {
                    var box = piece.getBoundingBox();
                    if (!box.isInside(x, box.minY(), z))
                        continue;
                    var settings = new StructurePlaceSettings().setRotation(piece.getRotation());
                    String name;
                    BlockPos base;
                    StructureTemplate template;
                    boolean known = true;
                    if (piece instanceof TemplateStructurePiece p && id.equals("igloo")) {
                        if (p.templatePosition().getY() != 90)
                            continue; // ignore the basement and its shaft
                        template = p.template();
                        name = "igloo/top";
                        settings.setRotationPivot(new BlockPos(3, 0, 5));
                        base = new BlockPos(cx << 4, 0, cz << 4);
                        var table = template.filterBlocks(base, settings, Blocks.CRAFTING_TABLE)
                                        .getFirst()
                                        .pos();
                        int y = highest(origin, table.getX(), table.getZ(), Blocks.CRAFTING_TABLE);
                        known = y >= origin.getMinY();
                        base = base.above(y - table.getY());
                    } else if (piece instanceof PoolElementStructurePiece p &&
                               p.getElement() instanceof SinglePoolElement el) {
                        var loc = el.getTemplateLocation();
                        if (loc == null || !loc.getPath().contains("/houses/"))
                            continue;
                        name = loc.getPath();
                        template = w.getStructureTemplateManager().get(loc).orElseThrow();
                        base = p.getPosition();
                    } else
                        continue;
                    int snow = Integer.MIN_VALUE;
                    for (var b : template.filterBlocks(base, settings, Blocks.SNOW_BLOCK))
                        if (b.pos().getX() == x && b.pos().getZ() == z)
                            snow = Math.max(snow, b.pos().getY());
                    return id + "," + name + "," + cx + "," + cz + "," +
                        (known && snow != Integer.MIN_VALUE ? snow : "");
                }
            }
        }
        return ",,,,";
    }

    static int highest(ChunkAccess ch, int x, int z, net.minecraft.world.level.block.Block block) {
        var p = new BlockPos.MutableBlockPos();
        for (int y = ch.getMaxY(); y >= ch.getMinY(); y--)
            if (ch.getBlockState(p.set(x, y, z)).is(block))
                return y;
        return ch.getMinY() - 1;
    }

    static String column(ChunkAccess ch, int x, int z) {
        var p = new BlockPos.MutableBlockPos();
        var changes = new StringJoiner(" ");
        net.minecraft.world.level.block.Block last = null;
        for (int y = ch.getMinY(); y <= ch.getMaxY(); y++) {
            var b = ch.getBlockState(p.set(x, y, z)).getBlock();
            if (b != last)
                changes.add(y + "=" + BuiltInRegistries.BLOCK.getKey(b).getPath());
            last = b;
        }
        return changes.toString();
    }

    // Let the player's tickets generate the column, without explicitly requesting the target.
    static ChunkAccess tracked(GameTestServer server, ServerLevel world, int x, int z, boolean move)
        throws Exception {
        var cache = world.getChunkSource();
        cache.setViewDistance(3);
        cache.setSimulationDistance(3);
        var profile = new GameProfile(UUID.randomUUID(), "Probe");
        var player = new ServerPlayer(server, world, profile, ClientInformation.createDefault());
        player.connection =
            new ServerGamePacketListenerImpl(server, new Connection(PacketFlow.SERVERBOUND), player,
                                             CommonListenerCookie.createInitial(profile, false));
        int west = move ? 4 : 0;
        player.setPos(x + .5 - 16 * west, 312, z + .5);
        var map = cache.chunkMap;
        var track = map.getClass().getDeclaredMethod("updatePlayerStatus", ServerPlayer.class,
                                                     boolean.class);
        track.setAccessible(true);
        track.invoke(map, player, true);
        try {
            for (int tick = 0; tick < 12000; tick++) {
                cache.tick(() -> true, false);
                while (cache.pollTask()) {
                }
                var ch = cache.getChunkNow((x >> 4) - west, z >> 4);
                if (ch != null && ch.getPersistedStatus() == ChunkStatus.FULL) {
                    if (move) {
                        var status = map.getLatestStatus(ChunkPos.pack(x >> 4, z >> 4));
                        Files.writeString(Path.of("move.log"),
                                          "seed=" + world.getSeed() + " tick=" + tick +
                                              " player=" + player.position() +
                                              " here=FULL target=" + status + "\n",
                                          StandardOpenOption.CREATE, StandardOpenOption.APPEND);
                    }
                    if (west == 0)
                        return ch;
                    player.setPos(x + .5 - 16 * (--west), 312, z + .5);
                    cache.move(player);
                }
                Thread.sleep(10);
            }
            throw new IllegalStateException("Player tracking did not complete the target");
        } finally {
            track.invoke(map, player, false);
        }
    }

    static ChunkAccess load(GameTestServer server, ServerLevel world, int x, int z, String[] args)
        throws Exception {
        if (args.length == 2)
            return tracked(server, world, x, z, args[1].equals("move"));
        int cx = x >> 4, cz = z >> 4;
        var neighbors = new ArrayList<ChunkAccess>();
        for (int i = 1; i < args.length; i += 2)
            neighbors.add(world.getChunk(cx + Integer.parseInt(args[i]),
                                         cz + Integer.parseInt(args[i + 1]), ChunkStatus.FULL,
                                         true));
        var chunk = world.getChunk(cx, cz, ChunkStatus.FULL, true);
        for (var n : neighbors) {
            var pos = n.getPos();
            if (world.getChunkSource().getChunkNow(pos.x(), pos.z()) != n)
                throw new IllegalStateException("Neighbor left memory while loading target");
        }
        return chunk;
    }

    public static void main(String[] args) throws Exception {
        SharedConstants.tryDetectVersion();
        var version = SharedConstants.getCurrentVersion();
        if (!version.stable() || !version.name().equals("26.4"))
            throw new IllegalStateException("Require release 26.4");
        Bootstrap.bootStrap();
        int min = Integer.parseInt(args[0]);
        try (var input = Files.newBufferedReader(Path.of("columns.txt"));
             var out = Files.newBufferedWriter(Path.of("result.csv"))) {
            String row = input.readLine();
            while (row != null) {
                long seed = Long.parseLong(row.split(" ")[0]);
                try (var server = open(seed)) {
                    var world = server.overworld();
                    do {
                        String[] fields = row.split(" ");
                        int x = Integer.parseInt(fields[1]), z = Integer.parseInt(fields[2]);
                        var ch = load(server, world, x, z, args);
                        if (ch.getPersistedStatus() != ChunkStatus.FULL)
                            throw new IllegalStateException("Incomplete chunk");
                        int y = highest(ch, x, z, Blocks.PACKED_ICE);
                        boolean found = y >= ch.getMinY();
                        String above =
                            !found ? ""
                            : y == ch.getMaxY()
                                ? "limit"
                                : BuiltInRegistries.BLOCK
                                      .getKey(
                                          ch.getBlockState(new BlockPos(x, y + 1, z)).getBlock())
                                      .getPath();
                        out.write(
                            seed + "," + x + "," + z + "," + (found ? y + "," + (y + 1) : ",") +
                            "," + (found && y >= min ? 1 : 0) + "," + above + "," +
                            structure(world, ch, x, z) +
                            (Boolean.getBoolean("column") ? "," + column(ch, x, z) : "") + "\n");
                        row = input.readLine();
                    } while (row != null && row.startsWith(seed + " "));
                }
            }
        }
        System.exit(0);
    }
}
