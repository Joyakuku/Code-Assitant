package main

import "C"

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"tailscale.com/net/bakedroots"
)

const pointerProtocol = "cmb-input-v1"

const inputTimeout = 300 * time.Millisecond

type inputWrite struct {
	wire  string
	until time.Time
}

type inputPipe struct {
	ctx         context.Context
	cancel      context.CancelFunc
	writes      chan inputWrite
	watchdog    *time.Timer
	mu          sync.Mutex
	ready       bool
	sent, ack   int64
	pending     [4]time.Time
	delay, host int64
}

// A stalled UI must not keep an unconfirmed command alive. Recheck
// under the same lock as confirm so late ACKs cannot revive a grant.
func (p *inputPipe) checkDeadline() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.watchdog = nil
	p.arm()
}

func (p *inputPipe) arm() {
	if p.ctx.Err() != nil || p.sent == p.ack || p.watchdog != nil {
		return
	}
	remaining := inputTimeout - time.Since(p.pending[p.ack%4])
	if remaining <= 0 {
		p.cancel()
		return
	}
	p.watchdog = time.AfterFunc(remaining, p.checkDeadline)
}

func (p *inputPipe) status(wire string) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.ctx.Err() != nil {
		return "closed"
	}
	if !p.ready {
		return "opening"
	}
	if p.sent > p.ack && time.Since(p.pending[p.ack%4]) >= inputTimeout {
		p.cancel()
		return "closed"
	}
	if wire != "" {
		var fields []json.RawMessage
		var seq int64
		if len(wire) > 256 || json.Unmarshal([]byte(wire), &fields) != nil || len(fields) != 5 ||
			json.Unmarshal(fields[0], &seq) != nil || seq != p.sent+1 || p.sent-p.ack >= 4 {
			return "invalid"
		}
		p.pending[p.sent%4] = time.Now()
		p.sent++
		select {
		case p.writes <- inputWrite{wire, p.pending[(p.sent-1)%4].Add(inputTimeout)}:
			p.arm()
		default:
			p.cancel()
			return "closed"
		}
	}
	return strconv.FormatInt(p.ack, 10) + "," + strconv.FormatInt(p.delay, 10) + "," + strconv.FormatInt(p.host, 10)
}

func (p *inputPipe) confirm(msg string) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.ctx.Err() != nil || (p.sent > p.ack && time.Since(p.pending[p.ack%4]) >= inputTimeout) {
		p.cancel()
		return false
	}
	if !p.ready {
		p.ready = msg == "0,0"
		return p.ready
	}
	a, b, ok := strings.Cut(msg, ",")
	seq, e1 := strconv.ParseInt(a, 10, 64)
	host, e2 := strconv.ParseInt(b, 10, 64)
	if !ok || e1 != nil || e2 != nil || host < 0 || host > 1000000 || seq != p.ack+1 || seq > p.sent {
		return false
	}
	p.delay = time.Since(p.pending[(seq-1)%4]).Microseconds()
	p.ack, p.host = seq, host
	return true
}

func (p *inputPipe) run(route *privateRoute, fields []string) {
	defer p.cancel()
	// Fixed tsnet peer and Serve port only. No system proxy, DNS fallback,
	// cookies on redirects, or alternative address supplied by the caller.
	tr := &http.Transport{DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
		if network != "tcp" || addr != route.host+":443" {
			return nil, net.ErrClosed
		}
		return route.connect(ctx)
	}, TLSClientConfig: &tls.Config{ServerName: route.host, RootCAs: bakedroots.Get(), MinVersion: tls.VersionTLS12}}
	defer tr.CloseIdleConnections()
	h := make(http.Header)
	for i, k := range []string{"Origin", "Cookie", "User-Agent", "X-CSRF-Token", "X-Stream-Ticket", "X-Stream-Access"} {
		h.Set(k, fields[i])
	}
	ctx, stop := context.WithTimeout(p.ctx, 2500*time.Millisecond)
	defer stop()
	conn, _, err := websocket.Dial(ctx, "wss://"+route.host+"/api/v2/app-stream/input", &websocket.DialOptions{
		HTTPClient: &http.Client{Transport: tr, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("redirect") }},
		HTTPHeader: h, Subprotocols: []string{pointerProtocol, fields[3]},
	})
	if err != nil {
		return
	}
	defer conn.CloseNow()
	if conn.Subprotocol() != pointerProtocol {
		return
	}
	conn.SetReadLimit(64)
	go func() {
		defer p.cancel()
		for {
			kind, data, err := conn.Read(p.ctx)
			if err != nil || kind != websocket.MessageText || !p.confirm(string(data)) {
				return
			}
		}
	}()
	// Ping waits for a pong. Do not serialize movement behind its RTT.
	go func() {
		defer p.cancel()
		tick := time.NewTicker(1500 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-p.ctx.Done():
				return
			case <-tick.C:
				ping, done := context.WithTimeout(p.ctx, time.Second)
				err := conn.Ping(ping)
				done()
				if err != nil {
					return
				}
			}
		}
	}()
	for {
		select {
		case <-p.ctx.Done():
			return
		case msg := <-p.writes:
			write, done := context.WithDeadline(p.ctx, msg.until)
			err := write.Err()
			if err == nil {
				err = conn.Write(write, websocket.MessageText, []byte(msg.wire))
			}
			done()
			if err != nil {
				return
			}
		}
	}
}

// One foreground route and one mouse grant. The access key also fences late
// calls from an older WindowLink so they cannot write to a new connection.
func inputCommand(command string) string {
	parts := strings.SplitN(command, "\n", 3)
	if len(parts) < 2 || len(parts[1]) != 64 || strings.Contains(command, "\r") {
		return "invalid"
	}
	state.Lock()
	defer state.Unlock()
	if parts[0] == "open" && len(parts) == 3 {
		var f []string
		if state.listener == nil || state.inputCtx == nil || state.inputCtx.Err() != nil || state.inputRoute == nil ||
			state.wake != nil || state.phase != "ready:"+strings.TrimPrefix(state.listener.Addr().String(), "127.0.0.1:") ||
			json.Unmarshal([]byte(parts[2]), &f) != nil || len(f) != 7 || f[0] != "https://"+state.inputRoute.host ||
			f[6] != "http://"+state.listener.Addr().String() || f[5] != parts[1] ||
			(state.input != nil && state.input.ctx.Err() == nil) {
			return "closed"
		}
		for _, v := range f {
			if v == "" || strings.ContainsAny(v, "\r\n\x00") {
				return "invalid"
			}
		}
		ctx, cancel := context.WithCancel(state.inputCtx)
		p := &inputPipe{ctx: ctx, cancel: cancel, writes: make(chan inputWrite, 4)}
		state.input, state.inputKey = p, parts[1]
		go p.run(state.inputRoute, f)
		return "opening"
	}
	p := state.input
	if p == nil || state.inputKey != parts[1] {
		return "closed"
	}
	switch parts[0] {
	case "close":
		p.cancel()
		state.input, state.inputKey = nil, ""
	case "status":
		return p.status("")
	case "send":
		if len(parts) == 3 {
			return p.status(parts[2])
		}
	}
	return "closed"
}

//export BridgeInput
func BridgeInput(cmd *C.char) *C.char {
	return C.CString(inputCommand(C.GoString(cmd)))
}
