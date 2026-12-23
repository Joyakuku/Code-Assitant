package io.github.try2love.code_assistant;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.GeneralSecurityException;
import java.util.*;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** One authenticated checkpoint followed by bounded, ordered deltas per host.
 * All operations run on the same private executor, including erasure. */
final class ReadingJournal {
    private static final int HOST = 8 << 20, TOTAL = 32 << 20;
    private static final int OVERHEAD = 4 + 12 + 16;
    private final File root;
    private final SecretKey secret;

    private final boolean grouped;
    // Only the current writer can append. Reopening a file starts a checkpoint.
    private String writer, receipt;
    private long committed;
    private int retained;
    private final List<byte[]> deltas = new ArrayList<>();
    private final List<byte[]> tags = new ArrayList<>();

    ReadingJournal(File root, SecretKey secret) {
        this(root, secret, true);
    }

    ReadingJournal(File root, SecretKey secret, boolean grouped) {
        this.grouped = grouped;
        this.root = root;
        this.secret = secret;
    }

    private File file(String id) throws IOException {
        if (!id.matches("[0-9a-f]{64}")) throw new IllegalArgumentException();
        if (!root.isDirectory() && !root.mkdirs()) throw new IOException();
        return new File(root, id);
    }

    private static byte[] aad(String host, long offset, byte[] prior) {
        return ("reading-v2:" + host + ":" + offset + ":" + Base64.getEncoder().encodeToString(prior))
                .getBytes(StandardCharsets.UTF_8);
    }

    private static byte[] tag(byte[] frame) {
        return Arrays.copyOfRange(frame, frame.length - 16, frame.length);
    }

    List<byte[]> read(String id) throws IOException, GeneralSecurityException {
        File f = file(id);
        List<byte[]> result = new ArrayList<>();
        if (!f.exists()) return result;
        if (f.length() > HOST) throw new IOException();
        try (RandomAccessFile in = new RandomAccessFile(f, "r")) {
            if (in.length() >= 4 && in.readInt() < 0) {
                readGroups(id, in, result);
                f.setLastModified(System.currentTimeMillis());
                return result;
            }
            in.seek(0);
            byte[] prior = new byte[0];
            while (in.getFilePointer() < in.length()) {
                long start = in.getFilePointer();
                if (in.length() - start < 4) break;
                int n = in.readInt();
                if (n <= 28 || n > HOST || result.size() >= 129) throw new IOException();
                if (in.length() - in.getFilePointer() < n) break; // Interrupted final append.
                byte[] frame = new byte[n];
                in.readFully(frame);
                Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
                cipher.init(Cipher.DECRYPT_MODE, secret, new GCMParameterSpec(128, frame, 0, 12));
                cipher.updateAAD(aad(id, start, prior));
                result.add(cipher.doFinal(frame, 12, n - 12));
                prior = tag(frame);
            }
        }
        if (result.isEmpty()) throw new IOException();
        f.setLastModified(System.currentTimeMillis());
        return result;
    }

    // Negative lengths distinguish grouped files from the original v2 log.
    // Block n replaces the last lowbit(n) patches. Its authenticated predecessor
    // is block n-lowbit(n), not the now redundant physical neighbor.
    private static byte[] groupAad(String id, int n, long offset, byte[] prior) {
        return aad("group1:" + id + ":" + n, offset, prior);
    }

    private void readGroups(String id, RandomAccessFile in, List<byte[]> result)
            throws IOException, GeneralSecurityException {
        long[] offsets = new long[129];
        int[] lengths = new int[129];
        long end = in.length(), pos = 0;
        int count = 0;
        while (end - pos >= 4) {
            in.seek(pos);
            int size = -in.readInt();
            if (size <= 28 || size > HOST - 4 || count == offsets.length) throw new IOException();
            if (end - pos - 4 < size) break; // uncommitted final append
            offsets[count] = pos;
            lengths[count++] = size;
            pos += 4L + size;
        }
        if (count == 0) throw new IOException();
        Deque<Integer> live = new ArrayDeque<>();
        for (int n = count - 1; n > 0; n &= n - 1) live.addFirst(n);
        live.addFirst(0);
        byte[] prior = new byte[0];
        for (int n : live) {
            in.seek(offsets[n] + 4);
            byte[] frame = new byte[lengths[n]];
            in.readFully(frame);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, secret, new GCMParameterSpec(128, frame, 0, 12));
            cipher.updateAAD(groupAad(id, n, offsets[n], prior));
            byte[] plain = cipher.doFinal(frame, 12, frame.length - 12);
            prior = tag(frame);
            if (n == 0) {
                result.add(plain);
                continue;
            }
            ByteBuffer block = ByteBuffer.wrap(plain);
            for (int i = 0; i < Integer.lowestOneBit(n); i++) {
                if (block.remaining() < 4) throw new IOException();
                int length = block.getInt();
                if (length <= 0 || length > block.remaining()) throw new IOException();
                byte[] delta = new byte[length];
                block.get(delta);
                result.add(delta);
            }
            if (block.hasRemaining()) throw new IOException();
        }
        if (result.size() != count) throw new IOException();
    }

    private void resetWriter() {
        writer = receipt = null;
        committed = retained = 0;
        for (byte[] delta : deltas) Arrays.fill(delta, (byte) 0);
        deltas.clear();
        tags.clear();
    }

    private byte[] pack(int n, byte[] data) {
        int from = n - Integer.lowestOneBit(n);
        int size = data.length + 4;
        for (int i = from; i < deltas.size(); i++) size += 4 + deltas.get(i).length;
        ByteBuffer block = ByteBuffer.allocate(size);
        for (int i = from; i < deltas.size(); i++) {
            byte[] item = deltas.get(i);
            block.putInt(item.length).put(item);
        }
        return block.putInt(data.length).put(data).array();
    }

    private void reserve(File target, long extra) throws IOException {
        File[] files = root.listFiles();
        if (files == null) throw new IOException();
        long size = extra;
        for (File f : files) size += f.length();
        Arrays.sort(files, Comparator.comparingLong(File::lastModified));
        for (File f : files) {
            if (size <= TOTAL) return;
            if (f.equals(target) || !f.getName().matches("[0-9a-f]{64}")) continue;
            long bytes = f.length();
            Files.delete(f.toPath());
            size -= bytes;
        }
        if (size > TOTAL) throw new IOException();
    }

    // The receipt belongs to this exact predecessor. Eviction, replacement or
    // interrupted writes force a fresh checkpoint instead of a detached delta.
    String write(String id, String expected, byte[] data) throws IOException, GeneralSecurityException {
        File f = file(id);
        File scratch = new File(root, "pending");
        Files.deleteIfExists(scratch.toPath());
        boolean append = expected != null;
        long start = append ? f.length() : 0;
        if (data.length == 0 || data.length + OVERHEAD > HOST) throw new IOException();
        int n = 0;
        byte[] patch = null;
        if (grouped && append) {
            if (!id.equals(writer) || !expected.equals(receipt) || committed != start ||
                    deltas.size() >= 128 || retained + data.length > 256 * 1024) return null;
            n = deltas.size() + 1;
            patch = data;
            data = pack(n, patch);
        }
        if (start + data.length + OVERHEAD > HOST) return null;
        byte[] prior = new byte[append ? 16 : 0];
        if (append) {
            if (start < OVERHEAD) return null;
            try (RandomAccessFile source = new RandomAccessFile(f, "r")) {
                source.seek(start - 16);
                source.readFully(prior);
            }
            if (!expected.equals(Base64.getEncoder().encodeToString(prior))) return null;
        }
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, secret);
        if (grouped && append) prior = tags.get(n - Integer.lowestOneBit(n));
        cipher.updateAAD(grouped ? groupAad(id, n, start, prior) : aad(id, start, prior));
        byte[] iv = cipher.getIV(), sealed = cipher.doFinal(data);
        if (iv.length != 12) throw new GeneralSecurityException();
        reserve(f, data.length + OVERHEAD);
        try {
            try (RandomAccessFile out = new RandomAccessFile(append ? f : scratch, "rw")) {
                out.seek(start);
                try {
                    out.writeInt((grouped ? -1 : 1) * (iv.length + sealed.length));
                    out.write(iv);
                    out.write(sealed);
                    out.getFD().sync();
                } catch (IOException error) {
                    out.setLength(start);
                    throw error;
                }
            }
            if (!append) Files.move(scratch.toPath(), f.toPath(),
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(scratch.toPath());
        }
        byte[] last = tag(sealed);
        String next = Base64.getEncoder().encodeToString(last);
        if (grouped) {
            if (!append) resetWriter();
            if (patch != null) {
                deltas.add(patch.clone());
                retained += patch.length;
            }
            tags.add(last);
            writer = id;
            committed = start + data.length + OVERHEAD;
            receipt = next;
        }
        return next;
    }

    void erase(String id) throws IOException {
        if (id.equals(writer)) resetWriter();
        Files.deleteIfExists(file(id).toPath());
        Files.deleteIfExists(new File(root, "pending").toPath());
    }
}
