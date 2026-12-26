package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http/httptest"
	"net/netip"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/types/key"
)

const testHost = "pc.test.ts.net"

type testWatch struct {
	ctx    context.Context
	events chan ipn.Notify
	closed bool
}

func (w *testWatch) Next() (ipn.Notify, error) {
	select {
	case <-w.ctx.Done():
		return ipn.Notify{}, w.ctx.Err()
	case n := <-w.events:
		return n, nil
	}
}

func (w *testWatch) Close() error { w.closed = true; return nil }

func TestWatchAndAuthorization(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		w := &testWatch{events: make(chan ipn.Notify)}
		start := time.Now()
		ctx, cancel := context.WithTimeout(t.Context(), 5*time.Minute)
		defer cancel()
		var ready atomic.Bool
		login := "https://login.tailscale.com/example"
		go func() {
			time.Sleep(31 * time.Second)
			ready.Store(true)
			state := ipn.Running
			w.events <- ipn.Notify{State: &state}
		}()
		var published bool
		result := awaitRunning(ctx, func(context.Context) (*ipnstate.Status, error) {
			if ready.Load() {
				return &ipnstate.Status{BackendState: "Running"}, nil
			}
			return &ipnstate.Status{BackendState: "NeedsLogin", AuthURL: login}, nil
		}, func(c context.Context) (nodeWatcher, error) { w.ctx = c; return w, nil }, func(phase, url string) {
			if phase != "login" || url != login {
				t.Fatal(phase)
			}
			published = true
		})
		if !published || !w.closed || result != "" || time.Since(start) != 31*time.Second {
			t.Fatal(published, w.closed, result, time.Since(start))
		}
	})
}

func TestRestoreDeadlineWithoutWatcher(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		result := awaitRunning(t.Context(), func(context.Context) (*ipnstate.Status, error) {
			return &ipnstate.Status{BackendState: "Starting", AuthURL: "https://login.tailscale.com.invalid/login"}, nil
		}, func(context.Context) (nodeWatcher, error) { return nil, io.EOF }, func(string, string) { t.Fatal("unexpected login") })
		if result != "timeout" || time.Since(start) != 30*time.Second {
			t.Fatal(result, time.Since(start))
		}
	})
}

func routeStatus() *ipnstate.Status {
	return &ipnstate.Status{BackendState: "Running", Peer: map[key.NodePublic]*ipnstate.PeerStatus{
		key.NewNode().Public(): {DNSName: testHost + ".", InNetworkMap: true, TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.70.1.1")}},
	}}
}

func TestWarmOnceAndFreshMap(t *testing.T) {
	for _, change := range []string{"unchanged", "removed", "expired", "key", "address", "engine-only", "stopped", "outside", "expired-socket", "shutdown"} {
		t.Run(change, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				st := routeStatus()
				reads, dials := 0, 0
				first, remote := net.Pipe()
				defer remote.Close()
				r := newRoute(testHost, func(context.Context) (*ipnstate.Status, error) { reads++; return st, nil }, func(_ context.Context, network, addr string) (net.Conn, error) {
					dials++
					if dials == 1 && network == "tcp" && addr == "100.70.1.1:443" {
						return first, nil
					}
					return nil, io.EOF
				})
				defer r.discardWarm()
				if result := r.prepare(t.Context()); result != "" {
					t.Fatal(result)
				}
				for node, p := range st.Peer {
					switch change {
					case "removed":
						delete(st.Peer, node)
					case "expired":
						p.Expired = true
					case "key":
						st = routeStatus()
					case "address":
						p.TailscaleIPs[0] = netip.MustParseAddr("100.70.1.2")
					case "engine-only":
						p.InNetworkMap = false
					case "stopped":
						st.BackendState = "Stopped"
					case "outside":
						p.TailscaleIPs[0] = netip.MustParseAddr("192.0.2.1")
					case "expired-socket":
						time.Sleep(4 * time.Second)
					case "shutdown":
						r.close()
					}
				}
				got, err := r.connect(t.Context())
				if change == "shutdown" {
					if got != nil || err != net.ErrClosed || reads != 1 || dials != 1 {
						t.Fatal("retired route accepted a dial")
					}
					if _, err := remote.Read(make([]byte, 1)); err != io.EOF {
						t.Fatal(err)
					}
					return
				}
				if reads != 2 {
					t.Fatal("missing fresh map")
				}
				switch change {
				case "unchanged":
					if got != first || err != nil || dials != 1 {
						t.Fatal(got, err, dials)
					}
					got.Close()
					if c, err := r.connect(t.Context()); c != nil || err != io.EOF || dials != 2 {
						t.Fatal("socket reused twice")
					}
				case "key", "address", "expired-socket":
					if got != nil || err != io.EOF || dials != 2 {
						t.Fatal("stale connection", got, err, dials)
					}
				default:
					if got != nil || err == nil || dials != 1 {
						t.Fatal("unauthorized dial")
					}
				}
				if _, err := remote.Read(make([]byte, 1)); err != io.EOF {
					t.Fatal(err)
				}
			})
		})
	}
}

func TestDialBudgetAndMapConvergence(t *testing.T) {
	for _, mode := range []string{"missing", "appears", "timeout", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				st := routeStatus()
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				n := 0
				start := time.Now()
				r := newRoute(testHost, func(c context.Context) (*ipnstate.Status, error) {
					n++
					if mode == "missing" || mode == "appears" && n == 1 {
						return &ipnstate.Status{BackendState: "Running"}, nil
					}
					return st, nil
				}, func(c context.Context, _, _ string) (net.Conn, error) {
					if mode == "appears" {
						a, b := net.Pipe()
						b.Close()
						return a, nil
					}
					if mode == "cancel" {
						cancel()
					}
					<-c.Done()
					return nil, c.Err()
				})
				defer r.discardWarm()
				res := r.prepare(ctx)
				want := map[string]string{"missing": "missing", "appears": "", "timeout": "offline", "cancel": "closed"}[mode]
				if res != want || time.Since(start) > 18*time.Second || mode == "appears" && n != 2 || mode == "cancel" && n != 1 {
					t.Fatal(res, n, time.Since(start))
				}
			})
		})
	}
}

func TestConcurrentConnects(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		st := routeStatus()
		var reads, dials atomic.Int32
		allow := make(chan struct{})
		r := newRoute(testHost, func(ctx context.Context) (*ipnstate.Status, error) {
			reads.Add(1)
			select {
			case <-allow:
				return st, nil
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}, func(ctx context.Context, _, _ string) (net.Conn, error) {
			dials.Add(1)
			<-ctx.Done()
			return nil, ctx.Err()
		})
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		var wg sync.WaitGroup
		for range cap(r.slots) + 3 {
			wg.Go(func() {
				if _, err := r.connect(ctx); !errors.Is(err, context.Canceled) {
					t.Error(err)
				}
			})
		}
		synctest.Wait()
		if reads.Load() != 1 {
			t.Fatal("duplicate peer lookup", reads.Load())
		}
		close(allow)
		synctest.Wait()
		if n := int(dials.Load()); n != cap(r.slots) {
			t.Fatal(n)
		}
		cancel()
		r.close()
		wg.Wait()
		if len(r.slots) != 0 {
			t.Fatal("leaked slot")
		}
	})
}

func TestCancelledTunnelDial(t *testing.T) {
	for _, cancelNode := range []bool{false, true} {
		node, stop := context.WithCancel(t.Context())
		request, cancel := context.WithCancel(t.Context())
		a, b := net.Pipe()
		h := tunnel{node, testHost, func(c context.Context) (net.Conn, error) {
			if cancelNode {
				stop()
			} else {
				cancel()
			}
			<-c.Done()
			return a, nil
		}}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequestWithContext(request, "CONNECT", testHost+":443", nil))
		if rec.Code != 502 {
			t.Fatal(rec.Code)
		}
		b.SetReadDeadline(time.Now().Add(time.Second))
		if _, err := b.Read(make([]byte, 1)); err != io.EOF {
			t.Fatal(err)
		}
		if !cancelNode && node.Err() != nil {
			t.Fatal("stopped unrelated requests")
		}
		stop()
		cancel()
		b.Close()
	}
}

func TestTunnelHalfClose(t *testing.T) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	srv := httptest.NewServer(tunnel{t.Context(), testHost, func(ctx context.Context) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "tcp4", ln.Addr().String())
	}})
	defer srv.Close()
	c, err := net.Dial("tcp", srv.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	until := time.Now().Add(3 * time.Second)
	c.SetDeadline(until)
	ln.(*net.TCPListener).SetDeadline(until)
	if _, err = io.WriteString(c, "CONNECT pc.test.ts.net:443 HTTP/1.1\r\nHost: pc.test.ts.net:443\r\n\r\nrequest"); err != nil {
		t.Fatal(err)
	}
	peer, err := ln.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer peer.Close()
	peer.SetDeadline(until)
	response := make([]byte, len("HTTP/1.1 200 Connection Established\r\n\r\n"))
	if _, err = io.ReadFull(c, response); err != nil {
		t.Fatal(err)
	}
	if err = c.(*net.TCPConn).CloseWrite(); err != nil {
		t.Fatal(err)
	}
	request, err := io.ReadAll(peer)
	if err != nil || string(request) != "request" {
		t.Fatal(string(request), err)
	}
	if _, err = io.WriteString(peer, "late reply"); err != nil {
		t.Fatal(err)
	}
	peer.Close()
	body, err := io.ReadAll(c)
	if err != nil || string(body) != "late reply" {
		t.Fatal(string(body), err)
	}
}

func TestResumeSlowFirstDial(t *testing.T) {
	for _, mode := range []string{"slow-dial", "slow-map", "fast-error"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				start := time.Now()
				ctx, cancel := context.WithTimeout(t.Context(), 2500*time.Millisecond)
				defer cancel()
				first, next := routeStatus(), routeStatus()
				var nextAddress string
				for _, p := range next.Peer {
					p.TailscaleIPs[0] = p.TailscaleIPs[0].Next()
					nextAddress = net.JoinHostPort(p.TailscaleIPs[0].String(), "443")
				}
				wantStart, wantDials := 1100*time.Millisecond, 2
				if mode == "fast-error" {
					wantStart = 150 * time.Millisecond
				}
				if mode == "slow-map" {
					wantDials = 1
				}
				reads, dials := 0, 0
				route := newRoute(testHost, func(c context.Context) (*ipnstate.Status, error) {
					reads++
					if reads == 1 {
						if mode == "slow-map" {
							<-c.Done()
						}
						return first, nil
					}
					return next, nil
				}, func(c context.Context, network, addr string) (net.Conn, error) {
					dials++
					if reads == 1 {
						if mode != "fast-error" {
							<-c.Done()
						}
						return nil, context.DeadlineExceeded
					}
					deadline, _ := c.Deadline()
					if network != "tcp" || addr != nextAddress || time.Since(start) != wantStart ||
						deadline.Sub(start) != 2500*time.Millisecond {
						t.Fatalf("second probe %s %s at %s until %s", network, addr, time.Since(start), deadline.Sub(start))
					}
					time.Sleep(1200 * time.Millisecond)
					a, b := net.Pipe()
					b.Close()
					return a, nil
				})
				defer route.close()
				if result := route.prepareInterval(ctx, true); result != "" || reads != 2 || dials != wantDials ||
					time.Since(start) != wantStart+1200*time.Millisecond || route.peer != peer(next, testHost) {
					t.Fatal(result, reads, dials, time.Since(start))
				}
			})
		})
	}
}

func TestResumeProbeStops(t *testing.T) {
	for _, tc := range []struct {
		mode, result      string
		deadline, elapsed time.Duration
		reads, dials      int
	}{
		{"own-limit", "timeout", 0, 2500, 2, 2},
		{"parent-first", "timeout", 900, 900, 1, 1},
		{"parent-backoff", "timeout", 100, 100, 1, 1},
		{"cancel-backoff", "closed", 0, 100, 1, 1},
		{"cancel-map", "closed", 0, 0, 1, 0},
		{"late-socket", "timeout", 1200, 1200, 2, 2},
		{"revoked", "missing", 0, 1100, 2, 1},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				start := time.Now()
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				if tc.deadline != 0 {
					var stop context.CancelFunc
					ctx, stop = context.WithTimeout(ctx, tc.deadline*time.Millisecond)
					defer stop()
				}
				reads, dials := 0, 0
				var remote net.Conn
				route := newRoute(testHost, func(context.Context) (*ipnstate.Status, error) {
					reads++
					st := routeStatus()
					if tc.mode == "cancel-map" {
						cancel()
					}
					if reads == 2 && tc.mode == "revoked" {
						for _, p := range st.Peer {
							p.Expired = true
						}
					}
					return st, nil
				}, func(c context.Context, _, _ string) (net.Conn, error) {
					dials++
					switch tc.mode {
					case "cancel-backoff":
						time.AfterFunc(100*time.Millisecond, cancel)
						return nil, net.ErrClosed
					case "parent-backoff":
						return nil, net.ErrClosed
					}
					<-c.Done()
					if tc.mode == "late-socket" && dials == 2 {
						a, b := net.Pipe()
						remote = b
						return a, nil
					}
					return nil, c.Err()
				})
				defer route.close()
				got := route.prepareInterval(ctx, true)
				if got != tc.result || reads != tc.reads || dials != tc.dials ||
					time.Since(start) != tc.elapsed*time.Millisecond || route.warm != nil {
					t.Fatal(got, reads, dials, time.Since(start))
				}
				if remote != nil {
					defer remote.Close()
					remote.SetReadDeadline(time.Now().Add(time.Millisecond))
					if _, err := remote.Read(make([]byte, 1)); err != io.EOF {
						t.Fatal("late socket still open", err)
					}
				}
			})
		})
	}
}

// A user-opened browser retains the original login deadline. The application
// must not poll the local API while hidden, even if the IPN bus is unavailable.
func TestHiddenBrowserLogin(t *testing.T) {
	for _, end := range []string{"resume", "cancel", "expire"} {
		t.Run(end, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				parent, stop := context.WithTimeout(t.Context(), 5*time.Minute)
				state.Lock()
				state.cancel, state.host, state.phase = stop, testHost, "starting"
				state.Unlock()
				defer func() {
					stop()
					state.Lock()
					state.cancel, state.host, state.phase, state.login, state.wake = nil, "", "", "", nil
					state.Unlock()
				}()
				start := time.Now()
				reads := 0
				running := false
				done := make(chan string, 1)
				go func() {
					done <- awaitRunning(parent, func(context.Context) (*ipnstate.Status, error) {
						reads++
						if running {
							return routeStatus(), nil
						}
						return &ipnstate.Status{BackendState: "NeedsLogin", AuthURL: "https://login.tailscale.com/example"}, nil
					}, func(context.Context) (nodeWatcher, error) { return nil, io.EOF }, report)
				}()
				synctest.Wait()
				if reads != 1 || BridgeSuspend() != 1 {
					t.Fatal("browser login not parked", reads)
				}
				synctest.Wait()
				time.Sleep(time.Minute)
				synctest.Wait()
				if reads != 1 {
					t.Errorf("hidden login polled %d times", reads-1)
				}
				want := ""
				switch end {
				case "resume":
					running = true
					if !resumeNode(testHost) {
						t.Fatal("could not resume")
					}
				case "cancel":
					BridgeStop()
					want = "closed"
				case "expire":
					want = "timeout"
				}
				result := <-done
				elapsed := time.Since(start)
				if result != want || end == "expire" && elapsed != 5*time.Minute ||
					end != "expire" && elapsed != time.Minute {
					t.Errorf("unexpected result %q at %s", result, elapsed)
				}
			})
		})
	}
}
