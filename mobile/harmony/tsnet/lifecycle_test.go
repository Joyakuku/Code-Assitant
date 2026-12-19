package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/ipn/ipnstate"
)

// Exercise the actual listener and hijacked CONNECT stream, with only the
// tailnet status and remote TCP peer replaced by isolated fixtures.
func TestParkedNode(t *testing.T) {
	ctx, stop := context.WithCancel(t.Context())
	startup, finish := context.WithTimeout(ctx, 5*time.Second)
	defer finish()
	state.Lock()
	state.cancel, state.host, state.phase = stop, testHost, "dialing"
	state.Unlock()
	var probes atomic.Int32
	var revoked atomic.Bool
	st := routeStatus()
	peers := make(chan net.Conn, 8)
	done := make(chan string, 1)
	go func() {
		done <- serveRoutes(ctx, startup, finish, testHost, func(context.Context) (*ipnstate.Status, error) {
			if revoked.Load() {
				return &ipnstate.Status{BackendState: "Stopped"}, nil
			}
			return st, nil
		}, func(context.Context, string, string) (net.Conn, error) {
			probes.Add(1)
			a, b := net.Pipe()
			peers <- b
			return a, nil
		})
	}()
	defer func() {
		stop()
		select {
		case <-done:
		case <-time.After(4 * time.Second):
			t.Error("node failed to exit")
		}
		state.Lock()
		state.cancel, state.wake, state.host, state.phase = nil, nil, "", ""
		state.Unlock()
		close(peers)
		for peer := range peers {
			peer.Close()
		}
	}()
	for i := 1; i <= 3; i++ {
		var addr string
		for until := time.Now().Add(2 * time.Second); time.Now().Before(until); {
			state.Lock()
			if state.wake == nil && strings.HasPrefix(state.phase, "ready:") {
				addr = "127.0.0.1:" + strings.TrimPrefix(state.phase, "ready:")
			}
			state.Unlock()
			if addr != "" {
				break
			}
			time.Sleep(time.Millisecond)
		}
		if addr == "" || int(probes.Load()) != i {
			t.Fatal("expected exactly one fresh probe", i, addr, probes.Load())
		}
		remote := <-peers
		client, err := net.DialTimeout("tcp4", addr, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		client.SetDeadline(time.Now().Add(2 * time.Second))
		remote.SetDeadline(time.Now().Add(2 * time.Second))
		fmt.Fprintf(client, "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\n\r\n", testHost, testHost)
		reader := bufio.NewReader(client)
		if line, err := reader.ReadString('\n'); err != nil || !strings.Contains(line, " 200 ") {
			t.Fatal(line, err)
		}
		reader.ReadString('\n')
		if BridgeSuspend() != 1 || BridgeSuspend() != 1 {
			t.Fatal("suspend was not idempotent")
		}
		if conn, err := net.DialTimeout("tcp4", addr, time.Second); err == nil {
			conn.Close()
			t.Fatal("old port still open")
		}
		if _, err := reader.ReadByte(); err != io.EOF {
			t.Fatal("client still open", err)
		}
		if _, err := remote.Read(make([]byte, 1)); err != io.EOF {
			t.Fatal("upstream still open", err)
		}
		client.Close()
		remote.Close()
		if ctx.Err() != nil || resumeNode("another.test.ts.net") {
			t.Fatal("wrong node lifetime or target")
		}
		state.Lock()
		phase := state.phase
		state.Unlock()
		if phase != "resuming" {
			t.Fatalf("lost prior readiness: %s", phase)
		}
		if i == 3 {
			revoked.Store(true)
		}
		if !resumeNode(testHost) || resumeNode(testHost) {
			t.Fatal("resume must consume exactly one suspension")
		}
	}
	select {
	case result := <-done:
		done <- result
		if result != "offline" || probes.Load() != 3 {
			t.Fatal("revoked target reused", result)
		}
	case <-time.After(4 * time.Second):
		t.Fatal("resume did not fail within budget")
	}
}

// Exercise the real proxy lifecycle and cancellation. The platform's route
// mismatch is represented by its stop decision. A generation here starts at
// serveRoutes, after login. Neither node control traffic nor device power is
// observable from the in-memory peer. Set BRIDGE_TEST_NODE_30S=1 for the
// full 5s background and 30s idle observation instead of the short CI run.
func TestNodeIntervalCost(t *testing.T) {
	away, idle := 10*time.Millisecond, 10*time.Millisecond
	if os.Getenv("BRIDGE_TEST_NODE_30S") == "1" {
		away, idle = 5*time.Second, 30*time.Second
	}
	for _, mode := range []string{"park", "close", "route-change", "hide-during-probe"} {
		t.Run(mode, func(t *testing.T) {
			var reads, dials atomic.Int32
			generations := 0
			var done chan string
			delayed := make(chan struct{})
			discarded := make(chan net.Conn, 1)
			start := func() {
				if done != nil {
					t.Fatal("overlapping generations")
				}
				generations++
				ctx, cancel := context.WithCancel(t.Context())
				startup, finish := context.WithTimeout(ctx, 5*time.Second)
				state.Lock()
				state.cancel, state.host, state.phase = cancel, testHost, "dialing"
				state.Unlock()
				st := routeStatus()
				done = make(chan string, 1)
				go func() {
					defer finish()
					done <- serveRoutes(ctx, startup, finish, testHost, func(context.Context) (*ipnstate.Status, error) {
						reads.Add(1)
						return st, nil
					}, func(c context.Context, _, _ string) (net.Conn, error) {
						a, b := net.Pipe()
						if dials.Add(1) == 2 && mode == "hide-during-probe" {
							close(delayed)
							<-c.Done()
							discarded <- b
						} else {
							b.Close()
						}
						return a, nil
					})
				}()
			}
			stop := func() {
				if done == nil {
					return
				}
				BridgeStop()
				if resumeNode(testHost) || BridgeSuspend() != 0 {
					t.Error("stop allowed a late resume")
				}
				select {
				case result := <-done:
					if result != "closed" {
						t.Error(result)
					}
				case <-time.After(3 * time.Second):
					t.Fatal("node failed to stop")
				}
				done = nil
				state.Lock()
				state.cancel, state.host, state.wake, state.phase = nil, "", nil, ""
				state.Unlock()
			}
			defer stop()
			ready := func() {
				for until := time.Now().Add(3 * time.Second); time.Now().Before(until); {
					revision := BridgePhaseRevision()
					state.Lock()
					ok := state.wake == nil && state.listener != nil && strings.HasPrefix(state.phase, "ready:")
					state.Unlock()
					if ok {
						return
					}
					BridgeWaitPhase(revision, 100)
				}
				t.Fatal("no fresh ready interval")
			}
			start()
			ready()
			if mode == "close" {
				stop()
			} else if BridgeSuspend() != 1 {
				t.Fatal("cannot suspend")
			}
			time.Sleep(away)
			if reads.Load() != 1 || dials.Load() != 1 {
				t.Fatal("unexpected background activity", reads.Load(), dials.Load())
			}
			switch mode {
			case "route-change", "close":
				stop()
				start()
			default:
				if !resumeNode(testHost) {
					t.Fatal("cannot resume node")
				}
			}
			want := int32(2)
			if mode == "hide-during-probe" {
				select {
				case <-delayed:
				case <-time.After(3 * time.Second):
					t.Fatal("no resume probe")
				}
				if BridgeSuspend() != 1 {
					t.Fatal("failed to cancel probe")
				}
				select {
				case peer := <-discarded:
					defer peer.Close()
					peer.SetReadDeadline(time.Now().Add(time.Second))
					if _, err := peer.Read(make([]byte, 1)); err != io.EOF {
						t.Fatal("late socket survived suspension", err)
					}
				case <-time.After(3 * time.Second):
					t.Fatal("probe was not cancelled")
				}
				if !resumeNode(testHost) {
					t.Fatal("probe cancellation retired the node")
				}
				want++
			}
			ready()
			if reads.Load() != want || dials.Load() != want {
				t.Fatal("unexpected resume cost", reads.Load(), dials.Load())
			}
			time.Sleep(idle)
			if reads.Load() != want || dials.Load() != want {
				t.Fatal("unexpected idle activity", reads.Load(), dials.Load())
			}
			t.Logf("background=%s idle=%s rebuilds=%d resumeLookups=%d resumeDials=%d backgroundAndIdleDials=0",
				away, idle, generations-1, reads.Load()-1, dials.Load()-1)
		})
	}
}
