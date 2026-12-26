package io.github.try2love.code_assistant;

// A local JVM contract test. Never loads the shared library or opens a socket.
public final class NodeSessionTest implements NodeSession.Engine {
    static final String HOST = "studio.demo.ts.net";
    String phase = "ready:1234", route = "42|wifi|ip";
    long clock;
    int wakes, stops;
    boolean rejectPark, rejectWake, failSnapshot;
    final NodeSession node = new NodeSession(this, () -> {
        if (failSnapshot) throw new SecurityException();
        return route;
    }, () -> clock);

    public String phase() { return phase; }
    public boolean park() { phase = "parked"; return !rejectPark; }
    public boolean wake(String host) {
        assert host.equals(HOST);
        assert phase.equals("parked");
        wakes++;
        phase = "dialing";
        return !rejectWake;
    }
    public void stop() { phase = "closed"; stops++; }

    private NodeSessionTest() { node.started(HOST, route); }

    public static void main(String[] args) throws Exception {
        var root = java.nio.file.Files.createTempDirectory("node-restore");
        var key = new byte[32];
        var dir = root.resolve("private-net");
        var vault = dir.resolve("identity.bin");
        try {
            assert !NodeSession.canRestore(root.toFile(), key);
            java.nio.file.Files.createDirectory(dir);
            java.nio.file.Files.createFile(vault);
            assert !NodeSession.canRestore(root.toFile(), key);
            java.nio.file.Files.write(vault, new byte[64]);
            assert !NodeSession.canRestore(root.toFile(), null);
            assert !NodeSession.canRestore(root.toFile(), new byte[1]);
            assert NodeSession.canRestore(root.toFile(), key);
        } finally {
            java.nio.file.Files.deleteIfExists(vault);
            java.nio.file.Files.deleteIfExists(dir);
            java.nio.file.Files.deleteIfExists(root);
        }
        var t = new NodeSessionTest();
        assert t.node.park() && t.node.park();
        assert !t.node.wake(HOST, false) && !t.node.wake("other.demo.ts.net", true);
        assert t.node.status(HOST, true).equals("parked") && t.wakes == 0;
        assert t.node.wake(HOST, true) && t.wakes == 1;
        assert t.node.status(HOST, true).equals("dialing");
        t.phase = "resuming";
        assert t.node.park() && t.node.wake(HOST, true) && t.wakes == 2;
        t.phase = "ready:4567";
        assert t.node.status(HOST, true).equals(t.phase);
        t.route = "43|wifi|ip";
        assert t.node.status(HOST, true).equals("changed") && t.node.idle();

        // A diagnostic probe or the service may win the race with Dart.
        assert t.node.status(HOST, true).equals("changed") && t.stops == 1;
        t = new NodeSessionTest();
        t.node.routeLost();
        t.node.routeLost();
        assert t.node.status(HOST, false).equals("changed");
        assert t.node.status(HOST, true).equals("changed") && t.stops == 1;
        assert !t.node.wake(HOST, true) && !t.node.readyForSync(HOST);
        try {
            t.node.status("other.demo.ts.net", true);
            throw new AssertionError("foreign route");
        } catch (IllegalStateException ok) {}
        t.phase = "ready:4567";
        t.node.started(HOST, t.route);
        assert t.node.status(HOST, true).equals(t.phase);
        t.node.routeLost();
        t.node.close();
        try {
            t.node.status(HOST, true);
            throw new AssertionError("explicit close");
        } catch (IllegalStateException ok) {}

        for (String changed : new String[]{"43|wifi|ip", "42|cell|ip", "42|wifi|new", "", null}) {
            t = new NodeSessionTest();
            assert t.node.park();
            t.failSnapshot = changed == null;
            t.route = changed;
            assert !t.node.wake(HOST, true) && t.wakes == 0 && t.stops == 1;
        }
        for (String p : new String[]{"login", "dialing", "starting", "offline", "closing"}) {
            t = new NodeSessionTest();
            t.phase = p;
            assert !t.node.park() && t.node.idle() && t.stops == 1;
        }
        t = new NodeSessionTest();
        t.rejectPark = true;
        assert !t.node.park() && t.node.idle();
        t = new NodeSessionTest();
        t.rejectWake = true;
        assert t.node.park() && !t.node.wake(HOST, true) && t.node.idle();

        t = new NodeSessionTest();
        t.phase = "login";
        long deadline = t.node.login(HOST);
        assert deadline == 300000L && t.node.park();
        assert t.node.status(HOST, false).equals("parked") && t.wakes == 0;
        t.clock = deadline - 1;
        assert t.node.status(HOST, true).equals("dialing") && t.wakes == 1;
        t.phase = "ready:3456";
        assert t.node.status(HOST, true).equals(t.phase);
        t.node.expire(deadline);
        assert !t.node.idle();
        t.node.close();
        assert !t.node.wake(HOST, true);

        t = new NodeSessionTest();
        t.phase = "login";
        t.clock = t.node.login(HOST);
        assert !t.node.park() && t.node.idle();
        t = new NodeSessionTest();
        t.phase = "login";
        deadline = t.node.login(HOST);
        assert t.node.park();
        t.clock = deadline;
        assert t.node.status(HOST, true).equals("changed") && t.wakes == 0;

        t = new NodeSessionTest();
        t.phase = "login";
        deadline = t.node.login(HOST);
        t.node.close();
        t.node.started(HOST, t.route);
        t.phase = "login";
        t.clock++;
        long second = t.node.login(HOST);
        t.node.expire(deadline);
        assert !t.node.idle();
        t.node.expire(second);
        assert t.node.idle();
        System.out.println("NodeSession lifecycle checks passed");
    }
}
