package main

import "C"
import (
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
	"unsafe"

	"tailscale.com/ipn"
	"tailscale.com/net/dnscache"
	"tailscale.com/net/netmon"
	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
)

var state struct {
	sync.Mutex
	cancel       context.CancelFunc
	phase, login string
	iface        netmon.Interface
	host         string
	wake         chan struct{} // non-nil while the app has withdrawn the proxy
	pause        context.CancelFunc
	listener     net.Listener
	inputCtx     context.Context
	inputRoute   *privateRoute
	input        *inputPipe
	inputKey     string
}

func init() {
	// No host TUN or Linux policy routing in the OHOS application sandbox.
	netns.SetEnabled(false)
	dnscache.Get().Forward = net.DefaultResolver
	if runtime.GOOS == "ios" {
		return
	}
	netmon.RegisterInterfaceGetter(func() ([]netmon.Interface, error) {
		state.Lock()
		defer state.Unlock()
		return []netmon.Interface{state.iface}, nil
	})
}
func report(phase, login string) {
	state.Lock()
	defer state.Unlock()
	if state.cancel == nil || state.phase == "closing" {
		return
	}
	state.phase = phase
	state.login = login
}

//export BridgeStart
func BridgeStart(input *C.char, key *C.uchar) C.int {
	fields := strings.Split(C.GoString(input), "|")
	if len(fields) < 3 || !filepath.IsAbs(fields[0]) || !serveHost.MatchString(fields[1]) || key == nil {
		return 0
	}
	var addrs []net.Addr
	for _, a := range fields[3:] {
		ip, n, e := net.ParseCIDR(a)
		if e == nil {
			n.IP = ip
			addrs = append(addrs, n)
		}
	}
	if len(addrs) == 0 && runtime.GOOS != "ios" {
		return 0
	}
	state.Lock()
	defer state.Unlock()
	if state.cancel != nil {
		return 0
	}
	state.iface = netmon.Interface{Interface: &net.Interface{Index: 1, Name: fields[2], MTU: 1500, Flags: net.FlagUp | net.FlagRunning}, AltAddrs: addrs}
	ctx, stop := context.WithCancel(context.Background())
	state.cancel = stop
	state.host = fields[1]
	state.phase = "starting"
	state.login = ""
	secret := C.GoBytes(unsafe.Pointer(key), 32)
	go func() {
		defer clear(secret)
		result := run(ctx, fields[0], fields[1], secret)
		stop()
		state.Lock()
		defer state.Unlock()
		if state.phase == "closing" {
			result = "closed"
		}
		state.phase = result
		state.cancel = nil
		state.host, state.wake = "", nil
		state.login = ""
	}()
	return 1
}
func discard(string, ...any) {}
func run(ctx context.Context, root, host string, key []byte) string {
	root = filepath.Join(root, "private-net")
	if os.MkdirAll(root, 0700) != nil {
		return "storage"
	}
	store, err := openVault(filepath.Join(root, "identity.bin"), key)
	if err != nil {
		return "storage"
	}
	name := "harmony-bridge"
	if runtime.GOOS == "android" || runtime.GOOS == "ios" {
		name = runtime.GOOS + "-bridge"
	}
	s := &tsnet.Server{Hostname: name, Dir: root, Store: store, Logf: discard, UserLogf: discard, SystemDial: (&net.Dialer{Timeout: 8 * time.Second}).DialContext}
	if s.Start() != nil {
		return "failed"
	}
	defer s.Close()
	lc, err := s.LocalClient()
	if err != nil {
		return "failed"
	}
	// The node belongs to exactly one native generation. Stop its local API
	// watcher before starting data traffic or closing the tsnet server.
	startup, finish := context.WithTimeout(ctx, 5*time.Minute)
	defer finish()
	if phase := awaitRunning(startup, lc.StatusWithoutPeers, func(c context.Context) (nodeWatcher, error) {
		return lc.WatchIPNBus(c, ipn.NotifyInitialState)
	}, report); phase != "" {
		return phase
	}
	report("dialing", "")
	return serveRoutes(ctx, startup, finish, host, lc.Status, s.Dial)
}

// A foreground interval owns all application sockets. Only the tsnet server
// spans intervals. The initial login deadline also bounds a hidden browser.
func serveRoutes(ctx, startup context.Context, finish context.CancelFunc, host string, status statusRead,
	dial func(context.Context, string, string) (net.Conn, error)) string {
	parent := startup
	first := true
	for {
		state.Lock()
		if ctx.Err() != nil {
			state.Unlock()
			return "closed"
		}
		if wake := state.wake; wake != nil {
			state.Unlock()
			select {
			case <-wake:
				continue
			case <-parent.Done():
				return "timeout"
			}
		}
		active, pause := context.WithCancel(ctx)
		state.pause = pause
		state.Unlock()

		route := newRoute(host, status, dial)
		budget := 2500 * time.Millisecond
		if first {
			end, _ := startup.Deadline()
			budget = time.Until(end)
		}
		probe, cancel := context.WithTimeout(active, budget)
		result := route.prepare(probe)
		cancel()
		if result == "" {
			result = serveProxy(active, route, func() {
				if first {
					finish()
					parent, first = ctx, false
				}
			})
		}
		state.Lock()
		paused := active.Err() != nil
		state.pause, state.listener = nil, nil
		state.Unlock()
		pause()
		route.close()
		if !paused || ctx.Err() != nil {
			return result
		}
	}
}

func serveProxy(ctx context.Context, route *privateRoute, ready func()) string {
	// Serialize publication with suspension, including login completing while
	// the browser is still on top. A cancelled interval never opens a port.
	state.Lock()
	if ctx.Err() != nil {
		state.Unlock()
		return "closed"
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		state.Unlock()
		return "failed"
	}
	ready()
	state.listener = listener
	state.inputCtx, state.inputRoute = ctx, route
	defer func() {
		state.Lock()
		defer state.Unlock()
		if state.inputRoute == route {
			if state.input != nil {
				state.input.cancel()
			}
			state.input, state.inputKey, state.inputCtx, state.inputRoute = nil, "", nil, nil
		}
	}()
	state.phase, state.login = "ready:"+strings.TrimPrefix(listener.Addr().String(), "127.0.0.1:"), ""
	state.Unlock()
	server := &http.Server{
		Handler:           tunnel{ctx, route.host, route.connect},
		ReadHeaderTimeout: 5 * time.Second,
		MaxHeaderBytes:    8192,
	}
	stop := context.AfterFunc(ctx, func() { server.Close() })
	defer stop()
	defer server.Close()
	if err = server.Serve(listener); err != http.ErrServerClosed && ctx.Err() == nil {
		return "failed"
	}
	return "closed"
}

//export BridgeSuspend
func BridgeSuspend() C.int {
	state.Lock()
	defer state.Unlock()
	if state.cancel == nil || state.phase == "closing" {
		return 0
	}
	if state.wake == nil {
		state.wake = make(chan struct{})
		if state.pause != nil {
			state.pause()
		}
		if state.listener != nil {
			state.listener.Close()
		}
		if strings.HasPrefix(state.phase, "ready:") {
			state.phase = "dialing"
		}
	}
	return 1
}

//export BridgeResume
func BridgeResume(host *C.char) C.int {
	if host != nil && resumeNode(C.GoString(host)) {
		return 1
	}
	return 0
}

func resumeNode(host string) bool {
	state.Lock()
	defer state.Unlock()
	if state.wake == nil || state.phase == "closing" || host != state.host {
		return false
	}
	close(state.wake)
	state.wake = nil
	return true
}

//export BridgeForget
func BridgeForget(input *C.char) C.int {
	root := C.GoString(input)
	state.Lock()
	defer state.Unlock()
	if state.cancel != nil || !filepath.IsAbs(root) {
		return 0
	}
	err := os.Remove(filepath.Join(root, "private-net", "identity.bin"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return 0
	}
	return 1
}

//export BridgeStop
func BridgeStop() {
	state.Lock()
	defer state.Unlock()
	if state.cancel != nil {
		state.phase = "closing"
		state.login = ""
		state.cancel()
	}
}

//export BridgeStatus
func BridgeStatus(login C.int) *C.char {
	state.Lock()
	defer state.Unlock()
	if state.wake != nil && state.phase != "closing" {
		return C.CString("parked")
	}
	if login != 0 {
		return C.CString(state.login)
	}
	return C.CString(state.phase)
}
func main() {}
