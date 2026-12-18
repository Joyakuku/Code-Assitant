package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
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
