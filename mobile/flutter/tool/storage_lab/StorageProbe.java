package io.github.try2love.code_assistant;

import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Bundle;
import android.os.SystemClock;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import java.io.File;
import java.util.Arrays;
import java.util.List;
import java.util.Random;
import java.util.concurrent.atomic.AtomicBoolean;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Synthetic data only. Each measurement uses the app's unmodified journal. */
public final class StorageProbe extends Instrumentation {
    private static final int N = 30;
    private static final int[] DEPTHS = {1, 8, 32, 64, 128};
    private static final String HOST = new String(new char[64]).replace((char) 0, 'a');
    private final byte[] snapshot = new byte[24000], old = new byte[2400];
    private final byte[][] deltas = new byte[128][180];
    private final AtomicBoolean finished = new AtomicBoolean();
    private volatile String phase = "start";
    private volatile long last;
    private boolean visible, stall, strategies;
    private ProbeActivity activity;
    private ReadingJournal journal;
    private SharedPreferences prefs;
    private SecretKey key;
    private String receipt;

    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        visible = args != null && "yes".equals(args.getString("visible"));
        stall = args != null && "yes".equals(args.getString("testTimeout"));
        strategies = args != null && "yes".equals(args.getString("strategies"));
        start();
    }

    private void complete(String status) {
        if (!finished.compareAndSet(false, true)) return;
        Bundle report = new Bundle();
        report.putString("result", status);
        report.putString("phase", phase);
        if (activity != null) activity.finish();
        finish("verified".equals(status) ? -1 : 0, report);
    }

    private void publish(String value) {
        if (finished.get()) throw new IllegalStateException();
        last = SystemClock.elapsedRealtime();
        Bundle data = new Bundle();
        data.putString("lab", value);
        sendStatus(1, data);
    }

    private void stage(String name, String message) {
        phase = name;
        publish("stage " + name);
        if (activity != null) activity.progress(message);
    }

    private void summary(String name, long[] values) {
        long[] sorted = values.clone();
        Arrays.sort(sorted);
        // Nearest rank, in microseconds. Keep the raw sequence for host verification.
        publish("metric " + name + " " + sorted[(values.length - 1) / 2] + " " +
            sorted[(values.length * 95 - 1) / 100] + " " + Arrays.toString(values));
    }

    private static void check(boolean valid) {
        if (!valid) throw new AssertionError();
    }

    private void saveLegacy() throws Exception {
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.ENCRYPT_MODE, key);
        c.updateAAD(new byte[32]);
        byte[] encrypted = c.doFinal(old);
        byte[] value = Arrays.copyOf(c.getIV(), 12 + encrypted.length);
        System.arraycopy(encrypted, 0, value, 12, encrypted.length);
        check(prefs.edit().putString("legacy", Base64.encodeToString(value, Base64.NO_WRAP)).commit());
    }

    private byte[] readLegacy() throws Exception {
        byte[] value = Base64.decode(prefs.getString("legacy", ""), Base64.NO_WRAP);
        Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
        c.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, value, 0, 12));
        c.updateAAD(new byte[32]);
        return c.doFinal(value, 12, value.length - 12);
    }

    private void checkpoint() throws Exception {
        receipt = journal.write(HOST, null, snapshot);
        check(receipt != null);
    }

    private void append(int index) throws Exception {
        receipt = journal.write(HOST, receipt, deltas[index]);
        check(receipt != null);
    }

    private void verify(List<byte[]> frames, int depth) {
        check(frames.size() == depth + 1 && Arrays.equals(frames.get(0), snapshot));
        for (int j = 0; j < depth; j++) check(Arrays.equals(frames.get(j + 1), deltas[j]));
    }

    private static long micros(long start) { return (System.nanoTime() - start) / 1000; }

    private void paired() throws Exception {
        long[] legacy = new long[N], append = new long[N], read = new long[N], growing = new long[N];
        for (int i = 0; i < N; i++) {
            old[0] = (byte) i;
            for (int turn = 0; turn < 2; turn++) {
                boolean baseline = (i + turn) % 2 == 0;
                phase = baseline ? "prefsWrite" : "append";
                long t = System.nanoTime();
                if (baseline) saveLegacy(); else append(i);
                (baseline ? legacy : append)[i] = micros(t);
            }
            phase = "prefsRead";
            long t = System.nanoTime();
            byte[] actual = readLegacy();
            read[i] = micros(t);
            check(Arrays.equals(actual, old));
            phase = "growing";
            t = System.nanoTime();
            List<byte[]> frames = journal.read(HOST);
            growing[i] = micros(t);
            verify(frames, i + 1);
            if (i % 5 == 4) publish("paired " + (i + 1));
        }
        summary("prefsWrite", legacy);
        summary("append", append);
        summary("prefsRead", read);
        summary("growing", growing);
    }

    private void measure(Context context) throws Exception {
        Random random = new Random(42);
        random.nextBytes(snapshot);
        random.nextBytes(old);
        for (byte[] delta : deltas) random.nextBytes(delta);
        stage("key", "准备系统密钥");
        long start = System.nanoTime();
        KeyGenerator generator = KeyGenerator.getInstance("AES", "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder("lab",
            KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build());
        key = generator.generateKey();
        publish("key_us " + micros(start));
        stage("warmup", "预热并核对两种存储");
        journal = new ReadingJournal(new File(context.getNoBackupFilesDir(), "lab"), key, false);
        prefs = context.getSharedPreferences("lab", 0);
        saveLegacy();
        check(Arrays.equals(readLegacy(), old));
        checkpoint();
        append(0);
        verify(journal.read(HOST), 1);
        checkpoint();
        stage("paired", "交替写入与回读 30 轮");
        if (strategies) {
            new StrategyProbe(context.getNoBackupFilesDir(), key, new StrategyProbe.Progress() {
                public void stage(String name, String message) { StorageProbe.this.stage(name, message); }
                public void emit(String line) { publish(line); }
                public void summary(String name, long[] samples) { StorageProbe.this.summary(name, samples); }
            }).run();
        } else {
            original();
        }
        stage("erase", "核对清理结果");
        journal.erase(HOST);
        check(journal.read(HOST).isEmpty() && prefs.edit().clear().commit());
    }

    private void original() throws Exception {
        paired();
        stage("checkpoint", "测量完整快照写入");
        long[] times = new long[N];
        for (int i = 0; i < N; i++) {
            snapshot[0] = (byte) i;
            long t = System.nanoTime();
            checkpoint();
            times[i] = micros(t);
            verify(journal.read(HOST), 0);
            if (i % 5 == 4) publish("checkpoint " + (i + 1));
        }
        summary("checkpoint", times);
        int depth = 0;
        for (int n : DEPTHS) {
            stage("fill" + n, "准备 " + n + " 条增量");
            while (depth < n) {
                append(depth++);
                if (depth % 16 == 0) publish("filled " + depth);
            }
            stage("read" + n, "回读 " + n + " 条增量，共 30 轮");
            for (int i = 0; i < N; i++) {
                long t = System.nanoTime();
                List<byte[]> frames = journal.read(HOST);
                times[i] = micros(t);
                verify(frames, n);
                if (i == 0 || i % 3 == 2) publish("read" + n + " " + (i + 1) + " " + times[i]);
            }
            summary("read" + n, times);
        }
    }

    @Override public void onStart() {
        last = SystemClock.elapsedRealtime();
        Thread guard = new Thread(() -> {
            while (!finished.get()) {
                SystemClock.sleep(250);
                if (SystemClock.elapsedRealtime() - last > (stall ? 1000 : 20000)) {
                    complete("timeout");
                    return;
                }
            }
        }, "storage-lab-deadline");
        guard.setDaemon(true);
        guard.start();
        try {
            Context context = getTargetContext();
            check(context.getPackageName().equals("io.github.try2love.code_assistant.continuitystorage"));
            stage("launch", "");
            if (stall) { SystemClock.sleep(3000); return; }
            if (visible) {
                activity = (ProbeActivity) startActivitySync(new Intent(context, ProbeActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            }
            measure(context);
            complete("verified");
        } catch (Throwable error) {
            complete(error.getClass().getSimpleName());
        }
    }
}
