package io.github.try2love.code_assistant;

import java.util.function.LongSupplier;
import java.util.function.Supplier;

/** Main-thread owner of one tsnet generation. No authorization URLs or cookies. */
final class NodeSession {
    interface Engine {
        String phase();
        boolean park();
        boolean wake(String host);
        void stop();
    }

    private final Engine engine;
    private final Supplier<String> network;
    private final LongSupplier clock;
    private String host = "", route = "", changedHost = "";
    private long loginDeadline;

    NodeSession(Engine engine, Supplier<String> network, LongSupplier clock) {
        this.engine = engine;
        this.network = network;
        this.clock = clock;
    }

    // A missing vault makes the shared Go store create a new identity.
    // Automatic launch may only resume an existing, encrypted node.
    static boolean canRestore(java.io.File root, byte[] key) {
        if (key == null || key.length != 32) return false;
        java.io.File vault = new java.io.File(root, "private-net/identity.bin");
        return vault.isFile() && vault.length() > 0;
    }

    boolean idle() { return host.isEmpty(); }

    void started(String target, String snapshot) {
        if (!idle() || target.isEmpty() || snapshot.isEmpty()) throw new IllegalStateException();
        changedHost = "";
        host = target;
        route = snapshot;
    }

    void close() {
        loginDeadline = 0;
        host = route = changedHost = "";
        engine.stop();
    }

    // Service callbacks can see a route loss before the foreground status
    // probe. Keep only its target until the next explicit close or start.
    void routeLost() {
        if (idle()) return;
        String previous = host;
        close();
        changedHost = previous;
    }

    long login(String target) {
        if (!"login".equals(status(target, true))) throw new IllegalStateException();
        loginDeadline = clock.getAsLong() + 300000L;
        return loginDeadline;
    }

    void expire(long deadline) {
        if (deadline == loginDeadline && deadline != 0) close();
    }

    private boolean authorizedInterval() {
        return loginDeadline != 0 && clock.getAsLong() < loginDeadline;
    }

    private boolean sameRoute() {
        try {
            return !route.isEmpty() && route.equals(network.get());
        } catch (RuntimeException unavailable) {
            return false;
        }
    }

    // A background reader can only continue an already verified route. This
    // check cannot wake a node, complete a login or start another connection.
    boolean readyForSync(String target) {
        return !idle() && host.equals(target) && loginDeadline == 0
                && sameRoute() && engine.phase().startsWith("ready:");
    }

    // Activity.onStop and the Flutter pause event can arrive in either order.
    boolean park() {
        if (idle()) return false;
        boolean retained = false;
        try {
            String phase = engine.phase();
            boolean eligible = loginDeadline != 0 ? authorizedInterval()
                    : phase.startsWith("ready:") || phase.equals("resuming") || phase.equals("parked");
            retained = eligible && engine.park();
            return retained;
        } finally {
            if (!retained) close();
        }
    }

    boolean wake(String target, boolean foreground) {
        if (idle() || !host.equals(target) || !foreground) return false;
        boolean resumed = false;
        try {
            resumed = (loginDeadline == 0 || authorizedInterval()) && sameRoute()
                    && engine.phase().equals("parked") && engine.wake(target);
            return resumed;
        } finally {
            if (!resumed) close();
        }
    }

    String status(String target, boolean foreground) {
        if (idle() && !changedHost.isEmpty() && changedHost.equals(target)) return "changed";
        if (idle() || !host.equals(target)) throw new IllegalStateException();
        if (!foreground) return "parked";
        if (!sameRoute() || (loginDeadline != 0 && !authorizedInterval())) {
            routeLost();
            return "changed";
        }
        String phase = engine.phase();
        // The browser returns to the original in-flight connect operation.
        // Ordinary suspended nodes require an explicit foreground wake.
        if (phase.equals("parked") && loginDeadline != 0) {
            if (!wake(target, true)) return "changed";
            phase = engine.phase();
        }
        if (phase.startsWith("ready:")) loginDeadline = 0;
        return phase;
    }
}
