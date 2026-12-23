package io.github.try2love.code_assistant;

import java.io.*;
import java.nio.file.*;
import java.util.*;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import static io.github.try2love.code_assistant.StrategyProbe.*;

public final class StrategyTest {
    public static void main(String[] args) throws Exception {
        SecretKey key = KeyGenerator.getInstance("AES").generateKey();
        Path root = Files.createTempDirectory("storage-strategies");
        for (Mode mode : Mode.values()) {
            byte[] base = new byte[24000];
            Store s = new Store(root.resolve(mode.name()).toFile(), key, mode, base);
            ByteArrayOutputStream truth = new ByteArrayOutputStream();
            truth.write(base);
            Random r = new Random(77);
            for (int n = 1; n <= COUNT; n++) {
                byte[] delta = new byte[STEP];
                r.nextBytes(delta);
                truth.write(delta);
                s.add(delta);
                Path pending = s.dir.toPath().resolve("pending");
                Files.write(pending, new byte[]{1, 2});
                require(Arrays.equals(Store.read(s.dir, key, mode), truth.toByteArray()));
                Files.delete(pending);
                if (n == 127 && mode == Mode.tree) {
                    Path missing = s.dir.toPath().resolve(id(s.token + "/96"));
                    byte[] good = Files.readAllBytes(missing);
                    Files.delete(missing);
                    boolean rejected = false;
                    try { Store.read(s.dir, key, mode); } catch (IOException expected) { rejected = true; }
                    require(rejected);
                    Files.write(missing, good);
                }
            }
            System.out.println(mode + " " + s.bytes);
            s.clear();
        }
        Files.delete(root);
    }
}
