package main

import (
	"context"
	"errors"
	"net"
	"strings"
	"sync"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/tsaddr"
	"tailscale.com/types/key"
	"tailscale.com/util/singleflight"
)

type nodeWatcher interface {
	Next() (ipn.Notify, error)
	Close() error
}

type statusRead func(context.Context) (*ipnstate.Status, error)

// State notifications are wakeups only. The local API remains authoritative
// for both the login URL and the current backend state.
func awaitRunning(parent context.Context, read statusRead, watch func(context.Context) (nodeWatcher, error), publish func(string, string)) string {
	// Only an interactive login can extend the initial 30s restoration.
	// Pausing the app never resets the original authorization deadline.
	restore, stop := context.WithTimeout(parent, 30*time.Second)
	defer stop()
	budget := restore
	for {
		active, end := beginInterval(parent, budget)
		if active == nil {
			if parent.Err() == context.Canceled {
				return "closed"
			}
			return "timeout"
		}
		running := watchRunning(active, budget, read, watch, func() {
			budget = parent
			stop()
		}, publish)
		paused := end()
		if running && !paused {
			return ""
		}
	}
}

// Limit the fallback timer and local bus watcher to a single visible interval.
func watchRunning(active, budget context.Context, read statusRead, watch func(context.Context) (nodeWatcher, error),
	interactive func(), publish func(string, string)) bool {
	ctx, cancel := context.WithCancel(active)
	wake := make(chan struct{}, 1)
	done := make(chan struct{})
	go func() {
		defer close(done)
		w, err := watch(ctx)
		if err != nil {
			return
		}
		defer w.Close()
		for {
			n, err := w.Next()
			if err != nil {
				return
			}
			if n.State != nil || n.BrowseToURL != nil {
				select {
				case wake <- struct{}{}:
				default:
				}
			}
		}
	}()
	defer func() { cancel(); <-done }()
	if deadline, ok := budget.Deadline(); ok {
		initial, stop := context.WithDeadline(ctx, deadline)
		defer stop()
		budget = initial
	} else {
		budget = ctx
	}
	poll := time.NewTicker(3 * time.Second)
	defer poll.Stop()
	for budget.Err() == nil {
		st, err := read(budget)
		if err == nil && budget.Err() == nil {
			if st.BackendState == "Running" {
				return true
			}
			if strings.HasPrefix(st.AuthURL, "https://login.tailscale.com/") {
				interactive()
				budget = ctx
				publish("login", st.AuthURL)
			} else if st.BackendState == "NeedsMachineAuth" {
				interactive()
				budget = ctx
			}
		}
		select {
		case <-budget.Done():
		case <-wake:
		case <-poll.C:
		}
	}
	return false
}

type target struct {
	addr string
	node key.NodePublic
}

// Ignore expired entries and peers retained only in engine statistics.
func peer(st *ipnstate.Status, host string) target {
	if !serveHost.MatchString(host) {
		return target{}
	}
	var selected target
	for node, p := range st.Peer {
		if p == nil || !p.InNetworkMap || p.Expired || node.IsZero() ||
			!strings.EqualFold(strings.TrimSuffix(p.DNSName, "."), host) {
			continue
		}
		if selected.addr != "" {
			return target{} // ambiguous authenticated name
		}
		for _, ip := range p.TailscaleIPs {
			if tsaddr.IsTailscaleIPv4(ip) {
				selected = target{net.JoinHostPort(ip.String(), "443"), node}
				break
			}
		}
	}
	return selected
}

var errMissing = errors.New("unknown peer")

type privateRoute struct {
	host    string
	status  statusRead
	dial    func(context.Context, string, string) (net.Conn, error)
	lookups singleflight.Group[string, target]
	slots   chan struct{}

	mu         sync.Mutex
	closed     bool
	connecting sync.WaitGroup
	warm       net.Conn
	peer       target
	expiry     *time.Timer
}

func newRoute(host string, status statusRead, dial func(context.Context, string, string) (net.Conn, error)) *privateRoute {
	return &privateRoute{host: host, status: status, dial: dial, slots: make(chan struct{}, 8)}
}

// Collapse overlapping local status reads only. Never share a socket between
// two CONNECT requests and never retain a status result for a later lookup.
func (r *privateRoute) resolve(ctx context.Context) (target, error) {
	result := <-r.lookups.DoChanContext(ctx, r.host, func(c context.Context) (target, error) {
		st, err := r.status(c)
		if err != nil {
			return target{}, err
		}
		if st.BackendState != "Running" {
			return target{}, net.ErrClosed
		}
		dest := peer(st, r.host)
		if dest.addr == "" {
			return target{}, errMissing
		}
		return dest, nil
	})
	return result.Val, result.Err
}

// Only retry establishing TCP before any WebView traffic. Allow a short
// convergence window when Running arrives just before the first peer map.
func (r *privateRoute) prepare(parent context.Context) string {
	return r.prepareInterval(parent, false)
}

const resumeProbeBudget = 2500 * time.Millisecond

// A status or socket can arrive after its deadline but before the timer
// goroutine publishes ctx.Err(). Never start a dial or keep a late socket.
func probeError(ctx context.Context) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if deadline, ok := ctx.Deadline(); ok && !time.Now().Before(deadline) {
		return context.DeadlineExceeded
	}
	return nil
}

func (r *privateRoute) probe(ctx context.Context) error {
	dest, err := r.resolve(ctx)
	if err != nil {
		return err
	}
	if err := probeError(ctx); err != nil {
		return err
	}
	conn, err := r.dial(ctx, "tcp", dest.addr)
	if err == nil {
		err = probeError(ctx)
	}
	if err != nil {
		if conn != nil {
			conn.Close()
		}
		return err
	}
	r.mu.Lock()
	r.warm, r.peer = conn, dest
	r.expiry = time.AfterFunc(3*time.Second, r.discardWarm)
	r.mu.Unlock()
	return nil
}

func (r *privateRoute) prepareInterval(parent context.Context, resumed bool) string {
	attempts, budget, dialLimit, backoff := 3, 18*time.Second, 10*time.Second, 500*time.Millisecond
	if resumed {
		attempts, budget, dialLimit, backoff = 2, resumeProbeBudget, 1100*time.Millisecond, 150*time.Millisecond
	}
	ctx, cancel := context.WithTimeout(parent, budget)
	defer cancel()
	var err error
	for attempt := 1; attempt <= attempts && probeError(ctx) == nil; attempt++ {
		var d context.Context
		var stop context.CancelFunc
		if resumed && attempt == attempts {
			// A fresh map and TCP handshake share only the original time left.
			d, stop = context.WithCancel(ctx)
		} else {
			d, stop = context.WithTimeout(ctx, dialLimit)
		}
		err = r.probe(d)
		// Immediate dial errors (even DeadlineExceeded) still need time for
		// the peer map to converge. A full first timeout already provided it.
		exhausted := resumed && probeError(d) == context.DeadlineExceeded
		stop()
		if err == nil {
			return ""
		}
		if attempt < attempts && !exhausted {
			select {
			case <-ctx.Done():
			case <-time.After(time.Duration(attempt) * backoff):
			}
		}
	}
	if parent.Err() == context.Canceled {
		return "closed"
	}
	if probeError(parent) == context.DeadlineExceeded || resumed && probeError(ctx) == context.DeadlineExceeded {
		return "timeout"
	}
	if errors.Is(err, errMissing) {
		return "missing"
	}
	return "offline"
}

// The HTTP listener may finish while a CONNECT handler is still dialing.
// Block new calls and join the active lookups/dials before tsnet.Close.
func (r *privateRoute) close() {
	r.mu.Lock()
	r.closed = true
	r.mu.Unlock()
	r.discardWarm()
	r.connecting.Wait()
}

func (r *privateRoute) discardWarm() {
	r.takeWarm(target{})
}

// Only a fresh map matching the same address and node key may claim the
// probe. Stop returning false means the expiry callback already owns it.
func (r *privateRoute) takeWarm(dest target) net.Conn {
	r.mu.Lock()
	conn := r.warm
	if conn == nil {
		r.mu.Unlock()
		return nil
	}
	valid := r.expiry.Stop() && r.peer == dest
	r.warm, r.peer, r.expiry = nil, target{}, nil
	r.mu.Unlock()
	if valid {
		return conn
	}
	conn.Close()
	return nil
}

func (r *privateRoute) connect(ctx context.Context) (net.Conn, error) {
	r.mu.Lock()
	if r.closed || ctx.Err() != nil {
		r.mu.Unlock()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, net.ErrClosed
	}
	r.connecting.Add(1)
	r.mu.Unlock()
	defer r.connecting.Done()
	select {
	case r.slots <- struct{}{}:
		defer func() { <-r.slots }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	dest, err := r.resolve(ctx)
	if err != nil {
		if ctx.Err() == nil {
			r.discardWarm()
		}
		return nil, err
	}
	if conn := r.takeWarm(dest); conn != nil {
		return conn, nil
	}
	return r.dial(ctx, "tcp", dest.addr)
}
