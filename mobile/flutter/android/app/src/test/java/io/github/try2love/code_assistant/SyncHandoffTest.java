package io.github.try2love.code_assistant;

import java.util.ArrayList;
import java.util.List;

public final class SyncHandoffTest implements SyncHandoff.Host {
    private static final String PC = "desktop.example.ts.net";
    private final SyncHandoff sync = new SyncHandoff(this);
    private final List<Boolean> replies = new ArrayList<>();
    private final List<String> ends = new ArrayList<>();
    private int launches, releases, parks;
    private boolean route = true, allowed = true;
    private long ticket;

    public boolean ready(String host) { return route && PC.equals(host); }
    public boolean launch(long token, String mode) {
        launches++;
        ticket = token;
        return allowed;
    }
    public void release(long token) {
        assert ticket == token;
        releases++;
    }
    public void park() { parks++; }
    public void stopped(long generation, String reason) { ends.add(generation + ":" + reason); }

    private SyncHandoffTest() { sync.visible(); sync.resumed(); }

    public static void main(String[] args) {
        // A service grant may carry an existing transport, never start or wake it.
        final class PassiveEngine implements NodeSession.Engine {
            String phase = "ready:4511";
            String route = "wifi";
            public String phase() { return phase; }
            public boolean park() { throw new AssertionError(); }
            public boolean wake(String host) { throw new AssertionError(); }
            public void stop() { throw new AssertionError(); }
        }
        var io = new PassiveEngine();
        var node = new NodeSession(io, () -> io.route, () -> 0L);
        assert !node.readyForSync(PC);
        node.started(PC, io.route);
        assert node.readyForSync(PC) && !node.readyForSync("other.example.ts.net");
        io.route = "cellular";
        assert !node.readyForSync(PC);
        io.route = "wifi";
        for (String phase : List.of("parked", "resuming", "offline", "login")) {
            io.phase = phase;
            assert !node.readyForSync(PC);
        }
        node.login(PC);
        io.phase = "ready:4511";
        assert !node.readyForSync(PC);
        assert node.status(PC, true).equals(io.phase) && node.readyForSync(PC);

        var t = new SyncHandoffTest();
        assert !t.sync.arm(PC, 1, "off");
        assert !t.sync.arm("other.example.ts.net", 1, "always");
        assert t.sync.arm(PC, 1, "smart") && t.launches == 0;
        t.sync.paused();
        assert t.launches == 1 && !t.sync.permits(PC);
        t.sync.hidden();
        assert t.parks == 0;
        t.sync.start(PC, 1, "smart", t.replies::add);
        assert t.replies.isEmpty() && !t.sync.permits(PC);
        t.sync.promoted(t.ticket);
        assert t.sync.permits(PC) && !t.sync.permits("other.example.ts.net");
        assert t.sync.permitsAlert(PC, 1) && !t.sync.permitsAlert(PC, 2);
        assert !t.sync.permitsAlert("other.example.ts.net", 1);
        assert t.replies.equals(List.of(true));
        t.sync.expired(t.ticket);
        assert t.sync.permits(PC);
        assert !t.sync.stop(2) && t.sync.permits(PC);
        assert t.sync.stop(1) && !t.sync.permits(PC) && t.parks == 1 && t.releases == 1;
        assert !t.sync.stop(1) && t.ends.isEmpty();
        t.sync.start(PC, 2, "smart", t.replies::add);
        assert t.replies.equals(List.of(true, false)) && t.launches == 1;

        // Temporary focus loss cancels the service before the next real hide.
        t = new SyncHandoffTest();
        assert t.sync.arm(PC, 1, "always");
        t.sync.paused();
        long stale = t.ticket;
        t.sync.promoted(stale);
        t.sync.resumed();
        assert t.releases == 1 && t.parks == 0 && !t.sync.permits(PC);
        t.sync.paused();
        assert t.ticket != stale;
        t.sync.promoted(stale);
        t.sync.cancel(stale, "user");
        t.sync.promoted(t.ticket);
        t.sync.hidden();
        t.sync.start(PC, 1, "always", t.replies::add);
        assert t.sync.permits(PC) && t.ends.isEmpty() && t.replies.equals(List.of(true));
        t.sync.visible(); t.sync.resumed();
        assert !t.sync.permitsAlert(PC, 1) && !t.sync.stop(1) && t.parks == 0;
        t.sync.start(PC, 1, "always", t.replies::add); // delayed hidden callback
        assert t.replies.equals(List.of(true, false)) && t.launches == 2;
        assert t.sync.arm(PC, 2, "always");

        // The still-visible Activity can lose the route before Dart's hide.
        t = new SyncHandoffTest();
        assert t.sync.arm(PC, 3, "always");
        t.sync.paused();
        stale = t.ticket;
        t.sync.promoted(stale);
        t.route = false;
        t.sync.checkRoute();
        t.sync.resumed();
        assert t.ends.equals(List.of("3:route")) && t.parks == 0;
        t.route = true;
        assert t.sync.arm(PC, 4, "always");
        t.sync.paused();
        t.sync.promoted(stale);
        t.sync.cancel(stale, "route");
        assert t.ends.size() == 1;

        // The OS refused to start. A duplicate or late acknowledgement cannot revive it.
        t = new SyncHandoffTest();
        t.allowed = false;
        t.sync.start(PC, 4, "smart", t.replies::add);
        t.sync.promoted(t.ticket);
        assert t.replies.equals(List.of(false)) && !t.sync.permits(PC);
        assert t.ends.equals(List.of("4:limited")) && t.parks == 0;
        t.sync.hidden();
        assert t.parks == 1;
        t.sync.visible(); t.sync.resumed();
        assert !t.sync.arm(PC, 4, "smart");

        // No Dart consumer, or no OS promotion: release bounded handoff resources.
        for (boolean systemFirst : new boolean[]{true, false}) {
            t = new SyncHandoffTest();
            assert t.sync.arm(PC, 7, "always");
            t.sync.paused();
            if (systemFirst) t.sync.promoted(t.ticket);
            else t.sync.start(PC, 7, "always", t.replies::add);
            t.sync.hidden(); t.sync.expired(t.ticket);
            assert t.parks == 1 && !t.sync.permits(PC);
            assert t.ends.equals(List.of("7:limited"));
            assert t.replies.equals(systemFirst ? List.of() : List.of(false));
        }

        for (String reason : List.of("user", "limited", "stopped", "route")) {
            t = new SyncHandoffTest();
            t.sync.start(PC, 1, "smart", t.replies::add);
            t.sync.promoted(t.ticket); t.sync.hidden();
            if (reason.equals("route")) { t.route = false; t.sync.checkRoute(); }
            else t.sync.cancel(t.ticket, reason);
            assert t.parks == 1 && !t.sync.permits(PC) && t.ends.equals(List.of("1:" + reason));
            assert !t.sync.arm(PC, 2, "always");
        }
        t = new SyncHandoffTest();
        t.sync.start(PC, 1, "smart", t.replies::add);
        t.route = false;
        t.sync.promoted(t.ticket);
        assert t.replies.equals(List.of(false)) && t.ends.equals(List.of("1:route"));

        t = new SyncHandoffTest();
        t.sync.start(PC, 3, "smart", t.replies::add);
        stale = t.ticket;
        assert t.sync.arm(PC, 4, "always");
        t.sync.start(PC, 4, "always", t.replies::add);
        t.sync.promoted(stale);
        assert !t.sync.stop(3) && t.replies.equals(List.of(false));
        t.sync.detach();
        t.sync.promoted(t.ticket);
        assert t.releases == 2 && !t.sync.permits(PC);
        assert t.replies.equals(List.of(false, false));
        System.out.println("Android foreground sync handoff checks passed");
    }
}
