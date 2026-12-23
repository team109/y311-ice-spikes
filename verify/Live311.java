import java.io.*;
import java.nio.file.Path;
import net.minecraft.world.level.storage.LevelStorageSource;

// Responses are tagged because vanilla also writes startup messages to stdout.
public class Live311 {
    public static void main(String[] args) throws Exception {
        try (var data = Village264.load();
             var access =
                 LevelStorageSource.createDefault(Path.of("work")).validateAndCreateAccess("live");
             var in = new BufferedReader(new InputStreamReader(System.in))) {
            var scan = new Village264(data, access, 0);
            System.out.println("@ready");
            for (String line; (line = in.readLine()) != null;) {
                String match = Align.test(scan, line, 311, false);
                System.out.println(match.isEmpty() ? "@miss" : "@roof " + match.strip());
            }
        }
        System.exit(0);
    }
}
