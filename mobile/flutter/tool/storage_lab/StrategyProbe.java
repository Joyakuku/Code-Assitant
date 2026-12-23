package io.github.try2love.code_assistant;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.*;
import javax.crypto.SecretKey;

/**
 * Isolated comparison, never a production format. Fixed-width synthetic
 * suffixes let all strategies reconstruct the exact same logical document.
 * Each packed record is committed through the real journal's atomic write.
 */
final class StrategyProbe {
    interface Progress {
        void stage(String name, String message);
        void emit(String line);
        void summary(String name, long[] samples);
    }
    enum Mode { flat, early, tail, tree }
    static final int COUNT = 128, STEP = 180;
    private final File root;
    private final SecretKey key;
    private final Progress progress;

    StrategyProbe(File root, SecretKey key, Progress progress) {
        this.root = root;
        this.key = key;
        this.progress = progress;
    }

    static void require(boolean condition) throws IOException {
        if (!condition) throw new IOException("invalid measurement");
    }

    static String id(String value) throws Exception {
        byte[] hash = MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
        StringBuilder out = new StringBuilder();
        for (byte b : hash) out.append(Integer.toHexString((b & 255) | 256).substring(1));
        return out.toString();
    }

    static final class Store {
        final Mode mode;
        final File dir;
        final ReadingJournal journal;
        final String base;
        // Only the writer retains suffixes. Readers discover the committed
        // endpoint from disk, never from a supplied expected length.
        final ByteArrayOutputStream suffix = new ByteArrayOutputStream();
        final byte[] snapshot;
        String token;
        long bytes;
        int count;

        Store(File dir, SecretKey key, Mode mode, byte[] snapshot) throws Exception {
            this.mode = mode;
            this.dir = dir;
            this.snapshot = snapshot;
            base = id("lab/" + mode);
            journal = new ReadingJournal(dir, key, false);
            token = journal.write(base, null, snapshot);
            require(token != null);
            bytes = snapshot.length + 32L;
        }

        void add(byte[] delta) throws Exception {
            require(delta.length == STEP && count < COUNT);
            int n = count + 1;
            if (mode == Mode.flat || mode == Mode.early) {
                byte[] data = delta;
                boolean checkpoint = mode == Mode.early && n % 8 == 0;
                if (mode == Mode.early) {
                    suffix.write(delta);
                    if (checkpoint) {
                        data = Arrays.copyOf(snapshot, snapshot.length + suffix.size());
                        System.arraycopy(suffix.toByteArray(), 0, data, snapshot.length, suffix.size());
                    }
                }
                token = journal.write(base, checkpoint ? null : token, data);
                require(token != null);
                bytes += data.length + 32L;
            } else {
                // A single atomic replacement publishes the current tail or
                // the merged rightmost run. Its id binds the snapshot receipt
                // and endpoint. Older runs are redundant only after commit.
                int width = mode == Mode.tree ? Integer.lowestOneBit(n) : n;
                byte[] old = suffix.toByteArray();
                byte[] data = new byte[width * STEP];
                int prior = data.length - STEP;
                System.arraycopy(old, old.length - prior, data, 0, prior);
                System.arraycopy(delta, 0, data, prior, STEP);
                require(journal.write(id(token + "/" + n), null, data) != null);
                bytes += data.length + 32L;
                suffix.write(delta);
                for (int end = n - 1; end > n - width; end -= Integer.lowestOneBit(end)) {
                    journal.erase(id(token + "/" + end));
                    if (mode == Mode.tail) break;
                }
            }
            count = n;
        }

        static byte[] read(File dir, SecretKey key, Mode mode) throws Exception {
            ReadingJournal reader = new ReadingJournal(dir, key, false);
            String base = id("lab/" + mode);
            ByteArrayOutputStream result = new ByteArrayOutputStream();
            List<byte[]> initial = reader.read(base);
            require(!initial.isEmpty());
            for (byte[] frame : initial) result.write(frame);
            if (mode == Mode.flat || mode == Mode.early) return result.toByteArray();
            require(initial.size() == 1);
            byte[] tag = new byte[16];
            try (RandomAccessFile f = new RandomAccessFile(new File(dir, base), "r")) {
                f.seek(f.length() - tag.length);
                f.readFully(tag);
            }
            String token = Base64.getEncoder().encodeToString(tag);
            Set<String> names = new HashSet<>(Arrays.asList(Objects.requireNonNull(dir.list())));
            names.remove(base);
            names.remove("pending");
            int n = COUNT;
            while (n > 0 && !names.contains(id(token + "/" + n))) n--;
            require(n > 0 || names.isEmpty());
            Deque<byte[]> blocks = new ArrayDeque<>();
            while (n > 0) {
                int width = mode == Mode.tree ? Integer.lowestOneBit(n) : n;
                List<byte[]> run = reader.read(id(token + "/" + n));
                require(run.size() == 1 && run.get(0).length == width * STEP);
                blocks.addFirst(run.get(0));
                n -= width;
            }
            for (byte[] block : blocks) result.write(block);
            return result.toByteArray();
        }

        void clear() throws IOException {
            for (File f : Objects.requireNonNull(dir.listFiles())) journal.erase(f.getName());
            Files.delete(dir.toPath());
        }
    }

    private static long us(long start) { return (System.nanoTime() - start) / 1000; }

    private void compare(String name, int size, int length, Mode[] modes) throws Exception {
        progress.stage(name, "对照写入 · " + size + " 字节快照");
        Random random = new Random(47);
        byte[] initial = new byte[size];
        random.nextBytes(initial);
        ByteArrayOutputStream expected = new ByteArrayOutputStream();
        expected.write(initial);
        Store[] stores = new Store[modes.length];
        long[][] writes = new long[modes.length][length];
        for (int i = 0; i < modes.length; i++)
            stores[i] = new Store(new File(root, name + modes[i]), key, modes[i], initial);
        for (int n = 1; n <= length; n++) {
            byte[] delta = new byte[STEP];
            random.nextBytes(delta);
            expected.write(delta);
            for (int j = 0; j < stores.length; j++) {
                int k = (j + n) % stores.length;
                long t = System.nanoTime();
                stores[k].add(delta);
                writes[k][n - 1] = us(t);
            }
            if (n % 8 == 0) progress.emit("write " + name + " " + n);
            if (n == length - 1 || n == length) {
                progress.stage(name + n, "交替回读 · " + n + " 条增量");
                byte[] reference = expected.toByteArray();
                long[][] times = new long[stores.length][30];
                for (int round = 0; round < 30; round++) {
                    for (int j = 0; j < stores.length; j++) {
                        int k = (round + j) % stores.length;
                        Store s = stores[k];
                        // Only one full linear baseline at 128. Avoid another
                        // minute of expensive reads at the adjacent endpoint.
                        if (s.mode == Mode.flat && n != length && round > 0) continue;
                        long t = System.nanoTime();
                        byte[] actual = Store.read(s.dir, key, s.mode);
                        times[k][round] = us(t);
                        require(Arrays.equals(actual, reference));
                    }
                    if (round % 2 == 1) progress.emit("read " + name + n + " " + (round + 1));
                }
                for (int i = 0; i < modes.length; i++)
                    if (modes[i] != Mode.flat || n == length)
                        progress.summary(name + n + modes[i], times[i]);
            }
        }
        for (int i = 0; i < modes.length; i++) {
            progress.summary(name + "Write" + modes[i], writes[i]);
            progress.emit("bytes " + name + modes[i] + " " + stores[i].bytes);
            stores[i].clear();
        }
    }

    void run() throws Exception {
        compare("normal", 24000, COUNT, Mode.values());
        compare("large", 262144, 32, new Mode[]{Mode.early, Mode.tail, Mode.tree});
    }
}
