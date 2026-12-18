package main

import (
	"bytes"
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/types/key"
	"testing"
	"time"
)

func TestVault(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state")
	k := bytes.Repeat([]byte{9}, 32)
	v, e := openVault(path, k)
	if e != nil {
		t.Fatal(e)
	}
	if e = v.WriteState("node", []byte("sensitive identity")); e != nil {
		t.Fatal(e)
	}
	raw, _ := os.ReadFile(path)
	if bytes.Contains(raw, []byte("sensitive")) {
		t.Fatal("plaintext")
	}
	v, e = openVault(path, k)
	if e != nil {
		t.Fatal(e)
	}
	if b, e := v.ReadState("node"); e != nil || string(b) != "sensitive identity" {
		t.Fatal("round trip")
	}
	if _, e = openVault(path, make([]byte, 32)); e == nil {
		t.Fatal("wrong key accepted")
	}
	raw[0] ^= 1
	os.WriteFile(path, raw, 0600)
	if _, e = openVault(path, k); e == nil {
		t.Fatal("tamper accepted")
	}
}
func TestPeer(t *testing.T) {
	st := &ipnstate.Status{Peer: map[key.NodePublic]*ipnstate.PeerStatus{key.NewNode().Public(): {InNetworkMap: true, DNSName: "pc.test.ts.net.", TailscaleIPs: []netip.Addr{netip.MustParseAddr("100.70.1.1")}}}}
	if peer(st, "pc.test.ts.net").addr != "100.70.1.1:443" {
		t.Fatal("missing peer")
	}
	for _, host := range []string{"pc.test.ts.net.evil", "other.test.ts.net", "pc.test.ts.net:80", "100.70.1.1", "pc.test.ts.net."} {
		if peer(st, host).addr != "" {
			t.Fatal(host)
		}
	}
}
func TestTunnel(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	a, b := net.Pipe()
	defer b.Close()
	h := tunnel{ctx, "pc.test.ts.net", func(context.Context) (net.Conn, error) { return a, nil }}
	for _, r := range []struct{ method, target string }{{"CONNECT", "other.test.ts.net:443"}, {"CONNECT", "pc.test.ts.net:80"}, {"GET", "http://pc.test.ts.net/"}} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest(r.method, r.target, nil))
		if w.Code != 403 {
			t.Fatal(r)
		}
	}
	srv := httptest.NewServer(h)
	defer srv.Close()
	c, e := net.Dial("tcp", srv.Listener.Addr().String())
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(2 * time.Second))
	b.SetDeadline(time.Now().Add(2 * time.Second))
	io.WriteString(c, "CONNECT pc.test.ts.net:443 HTTP/1.1\r\nHost: pc.test.ts.net:443\r\n\r\nhello")
	check := func(r io.Reader, want string) {
		got := make([]byte, len(want))
		if _, e := io.ReadFull(r, got); e != nil || string(got) != want {
			t.Fatalf("%q %v", got, e)
		}
	}
	check(c, "HTTP/1.1 200 Connection Established\r\n\r\n")
	check(b, "hello")
	io.WriteString(b, "reply")
	check(c, "reply")
	cancel()
	if _, e = c.Read(make([]byte, 1)); e != io.EOF {
		t.Fatal(e)
	}
}

var _ http.Handler = tunnel{}
