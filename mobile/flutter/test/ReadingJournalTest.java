package io.github.try2love.code_assistant;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.GeneralSecurityException;
import java.util.*;
import javax.crypto.KeyGenerator;

public final class ReadingJournalTest {
    static void require(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    public static void main(String[] args) throws Exception {
        File root = Files.createTempDirectory("reading").toFile();
        String id = "a".repeat(64), other = "b".repeat(64);
        var secret = KeyGenerator.getInstance("AES").generateKey();
        ReadingJournal journal = new ReadingJournal(root, secret);
        Path file = root.toPath().resolve(id);
        try {
            byte[] body = "synthetic message only".getBytes(StandardCharsets.UTF_8);
            String initial = journal.write(id, null, body);
            require(!Files.readString(file, StandardCharsets.ISO_8859_1).contains("synthetic"));
            String last = journal.write(id, initial, body);
            require(journal.write(id, initial, body) == null);
            require(journal.read(id).size() == 2);
            Files.write(file, new byte[]{-1, -1, -1, -50, 7}, StandardOpenOption.APPEND);
            require(Arrays.equals(journal.read(id).get(1), body));
            require(journal.write(id, last, body) == null);
            journal.write(id, null, body);
            require(journal.read(id).size() == 1);
            Files.copy(file, root.toPath().resolve(other));
            try { journal.read(other); throw new AssertionError(); }
            catch (GeneralSecurityException expected) { }
            byte[] damaged = Files.readAllBytes(file);
            damaged[damaged.length - 1] ^= 1;
            Files.write(file, damaged);
            try { journal.read(id); throw new AssertionError(); }
            catch (GeneralSecurityException expected) { }
            journal.erase(id);
            journal.erase(other);
            require(journal.read(id).isEmpty());
            ReadingJournal legacy = new ReadingJournal(root, secret, false);
            String token0 = legacy.write(id, null, body);
            legacy.write(id, token0, body);
            require(journal.read(id).size() == 2);
            String current = journal.write(id, null, body);
            List<byte[]> truth = new ArrayList<>();
            truth.add(body);
            Random random = new Random(42);
            for (int i = 1; i <= 128; i++) {
                byte[] data = new byte[1 + random.nextInt(350)];
                random.nextBytes(data);
                truth.add(data);
                byte[] before = Files.readAllBytes(file);
                current = journal.write(id, current, data);
                require(current != null);
                ReadingJournal cold = new ReadingJournal(root, secret);
                List<byte[]> got = cold.read(id);
                require(got.size() == i + 1 && cold.write(id, current, body) == null);
                for (int k = 0; k <= i; k++) require(Arrays.equals(truth.get(k), got.get(k)));
                if (i == 128 || i == 64 || i == 7) {
                    byte[] after = Files.readAllBytes(file);
                    for (int len : new int[]{before.length + 1, before.length + 4, after.length - 1}) {
                        Files.write(file, Arrays.copyOf(after, len));
                        require(cold.read(id).size() == i);
                    }
                    Files.write(file, after);
                }
            }
            require(journal.write(id, current, body) == null);
            byte[] broken = Files.readAllBytes(file);
            broken[broken.length - 1] ^= 1;
            Files.write(file, broken);
            try { journal.read(id); throw new AssertionError(); }
            catch (GeneralSecurityException expected) { }
            current = journal.write(id, null, body);
            require(journal.write(id, current, new byte[262145]) == null);
            require(journal.read(id).size() == 1);
            journal.erase(id);
            require(journal.write(id, current, body) == null);
            byte[] large = new byte[(8 << 20) - 32];
            for (int i = 0; i < 5; i++) {
                String host = String.valueOf(i).repeat(64);
                String token = journal.write(host, null, large);
                require(journal.write(host, token, body) == null);
                require(Arrays.stream(root.listFiles()).mapToLong(File::length).sum() <= (32 << 20));
                new File(root, host).setLastModified(1000L + i);
            }
            require(journal.read("0".repeat(64)).isEmpty());
            try { journal.write(id, null, new byte[8 << 20]); throw new AssertionError(); }
            catch (IOException expected) { }
            System.out.println("ReadingJournal integrity, interruption, capacity, eviction and isolation passed");
        } finally {
            for (File f : root.listFiles()) Files.delete(f.toPath());
            Files.delete(root.toPath());
        }
    }
}
