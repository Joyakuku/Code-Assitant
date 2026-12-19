package io.github.try2love.code_assistant;

import java.util.function.Consumer;

/**
 * Main-thread handoff of the existing connection, not an owner of another node.
 * A visible candidate, a foreground service grant and a Dart consumer are separate.
 * Only a matching pair of grant and consumer can use the node while hidden.
 */
public final class SyncHandoff {
    interface Host {
        boolean ready(String host);
        boolean launch(long token, String mode);
        void release(long token);
        void park();
        void stopped(long generation, String reason);
    }

    // Service tokens are unique across engines. A Dart generation is scoped to one engine.
    private static long sequence = System.nanoTime();
    private final Host host;
    private long generation = -1, token;
    private String target, mode;
    private boolean visible, paused, detached, granted, claimed;
    private Consumer<Boolean> pending;

    SyncHandoff(Host host) { this.host = host; }

    void visible() { visible = true; }

    void paused() {
        paused = true;
        if (target != null && token == 0) launch();
    }

    void hidden() {
        paused = false;
        visible = false;
        if (token == 0) host.park();
    }

    void resumed() {
        // End the grant before any delayed background alert can arrive at a
        // foreground Activity. A temporary interruption keeps the candidate
        // for the next pause. A hidden window needs a new verified generation.
        if (token != 0) {
            if (paused) release();
            else clear(null);
        }
        paused = false;
    }

    boolean arm(String name, long next, String policy) {
        if (detached || next < 0 || next < generation ||
                !("smart".equals(policy) || "always".equals(policy))) return false;
        if (next == generation) return name.equals(target) && policy.equals(mode);
        if (!visible || !host.ready(name)) return false;
        release();
        generation = next;
        target = name;
        mode = policy;
        if (paused) launch();
        return target != null;
    }

    void start(String name, long next, String policy, Consumer<Boolean> reply) {
        if (!arm(name, next, policy) || pending != null || (!visible && token == 0)) {
            reply.accept(false);
            return;
        }
        claimed = true;
        pending = reply;
        if (token == 0) launch();
        if (granted) resolve(true);
    }

    private void launch() {
        if (!visible || !host.ready(target)) {
            clear("route");
            return;
        }
        token = ++sequence;
        if (!host.launch(token, mode)) clear("limited");
    }

    void promoted(long owner) {
        if (owner == 0 || token != owner) return;
        if (!host.ready(target)) {
            clear("route");
            return;
        }
        granted = true;
        resolve(true);
    }

    boolean permits(String name) {
        return claimed && granted && target.equals(name) && host.ready(target);
    }

    boolean permitsAlert(String name, long owner) {
        return generation == owner && permits(name);
    }

    void checkRoute() {
        if (token != 0 && !host.ready(target)) clear("route");
    }

    void expired(long owner) {
        if (token == owner && owner != 0 && !(claimed && granted)) clear("limited");
    }

    private void resolve(boolean ok) {
        Consumer<Boolean> reply = pending;
        pending = null;
        if (reply != null) reply.accept(ok);
    }

    private void release() {
        long old = token;
        token = 0;
        granted = claimed = false;
        if (old != 0) host.release(old);
        resolve(false);
    }

    private void clear(String reason) {
        if (target == null) return;
        long previous = generation;
        target = mode = null;
        release();
        if (!visible && !detached) host.park();
        if (reason != null && !detached) host.stopped(previous, reason);
    }

    void cancel(long owner, String reason) {
        if (owner == token && owner != 0) clear(reason);
    }

    boolean stop(long next) {
        if (target == null || generation != next) return false;
        clear(null);
        return true;
    }

    void reset() { clear(null); }

    void detach() {
        detached = true;
        reset();
    }
}
