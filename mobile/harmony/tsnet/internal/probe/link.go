// Package probe implements an isolated IPv4/TCP hop for a dedicated test
// CONNECT. It has no OS interface, name resolver, route or external listener.
package probe

import (
	"context"
	"errors"
	"math/rand/v2"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
)

type Profile struct{ RTT, Down, Up, Loss int } // ms, Mbps, Mbps, losses per 1000 packets per direction
var Profiles = [...]Profile{{0, 0, 0, 0}, {30, 300, 50, 0}, {60, 100, 30, 1}, {100, 50, 10, 3}, {200, 300, 50, 0}, {250, 20, 10, 5}, {400, 10, 5, 10}, {50, 100, 30, 0}, {500, 8, 3, 30}, {150, 40, 10, 5}}

type counts struct{ packets, drops, bytes atomic.Uint64 }
type endpoint struct {
	s    *stack.Stack
	link *channel.Endpoint
	addr tcpip.FullAddress
}
type Link struct {
	ctx      context.Context
	cancel   context.CancelFunc
	ends     [2]endpoint
	listener net.Listener
	group    sync.WaitGroup
	close    sync.Once
	cfg      atomic.Pointer[Profile]
	base     time.Duration
	totals   [2]counts
	wave     bool
}

func machine(last byte) (endpoint, error) {
	s := stack.New(stack.Options{NetworkProtocols: []stack.NetworkProtocolFactory{ipv4.NewProtocol}, TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol}})
	e := endpoint{s, channel.New(2048, 1500, ""), tcpip.FullAddress{NIC: 1, Addr: tcpip.AddrFrom4([4]byte{192, 0, 2, last}), Port: 443}}
	if err := s.CreateNIC(1, e.link); err != nil {
		s.Destroy()
		return endpoint{}, errors.New("NIC")
	}
	a := tcpip.ProtocolAddress{Protocol: ipv4.ProtocolNumber, AddressWithPrefix: e.addr.Addr.WithPrefix()}
	if err := s.AddProtocolAddress(1, a, stack.AddressProperties{}); err != nil {
		s.Destroy()
		return endpoint{}, errors.New("address")
	}
	s.SetRouteTable([]tcpip.Route{{Destination: header.IPv4EmptySubnet, NIC: 1}})
	return e, nil
}

func New(parent context.Context, profile, baseline int) (*Link, error) {
	if profile < 0 || profile >= len(Profiles) || baseline < 0 || baseline > 3000 {
		return nil, errors.New("invalid profile")
	}
	ctx, cancel := context.WithCancel(parent)
	l := &Link{ctx: ctx, cancel: cancel, base: time.Duration(baseline) * time.Millisecond, wave: profile >= 7}
	l.cfg.Store(&Profiles[profile])
	var err error
	for i := range l.ends {
		l.ends[i], err = machine(byte(i + 1))
		if err != nil {
			l.Close()
			return nil, err
		}
	}
	server := l.ends[1]
	l.listener, err = gonet.ListenTCP(server.s, server.addr, ipv4.ProtocolNumber)
	if err != nil {
		l.Close()
		return nil, err
	}
	for i := range l.ends {
		l.group.Add(1)
		go l.forward(i)
	}
	return l, nil
}
func (l *Link) Wave(n int) bool {
	if !l.wave || n < 7 || n > 9 || l.ctx.Err() != nil {
		return false
	}
	l.cfg.Store(&Profiles[n])
	return true
}
func (l *Link) Stats() [6]uint64 {
	var out [6]uint64
	for i := range l.totals {
		v := &l.totals[i]
		out[3*i] = v.packets.Load()
		out[3*i+1] = v.drops.Load()
		out[3*i+2] = v.bytes.Load()
	}
	return out
}
func (l *Link) Close() {
	l.close.Do(func() {
		l.cancel()
		if l.listener != nil {
			l.listener.Close()
		}
		l.group.Wait()
		for _, e := range l.ends {
			if e.s != nil {
				e.s.Destroy()
			}
		}
	})
}

type flight struct {
	at  time.Time
	pkt *stack.PacketBuffer
}

func (l *Link) forward(i int) {
	defer l.group.Done()
	src, dst := l.ends[i].link, l.ends[1-i].link
	q := make(chan flight, 2048)
	done := make(chan struct{})
	go func() {
		defer close(done)
		timer := time.NewTimer(time.Hour)
		defer timer.Stop()
		for f := range q {
			if wait := time.Until(f.at); wait > 0 && l.ctx.Err() == nil {
				timer.Reset(wait)
				select {
				case <-timer.C:
				case <-l.ctx.Done():
				}
			}
			if l.ctx.Err() == nil {
				dst.InjectInbound(ipv4.ProtocolNumber, f.pkt)
			}
			f.pkt.DecRef()
		}
	}()
	defer func() { close(q); <-done }()
	rng := rand.New(rand.NewPCG(1216, uint64(i+1)))
	var ready time.Time
	stats := &l.totals[i]
	for l.ctx.Err() == nil {
		pkt := src.ReadContext(l.ctx)
		if pkt == nil {
			return
		}
		n := pkt.Size()
		stats.packets.Add(1)
		stats.bytes.Add(uint64(n))
		p := l.cfg.Load()
		if rng.IntN(1000) < p.Loss {
			stats.drops.Add(1)
			pkt.DecRef()
			continue
		}
		rate := p.Up
		if i == 1 {
			rate = p.Down
		}
		now := time.Now()
		if now.After(ready) {
			ready = now
		}
		if rate > 0 {
			ready = ready.Add(time.Duration(n * 8000 / rate))
		}
		delay := (time.Duration(p.RTT)*time.Millisecond - l.base) / 2
		if l.wave {
			delay += time.Duration(rng.IntN(10001)-5000) * time.Microsecond
		}
		fresh := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: pkt.ToBuffer()})
		pkt.DecRef()
		select {
		case q <- flight{ready.Add(max(0, delay)), fresh}:
		case <-l.ctx.Done():
			fresh.DecRef()
			return
		}
	}
}

// Pair has one accept loop, owned only by the caller that serializes dials.
func (l *Link) Pair(ctx context.Context) (net.Conn, net.Conn, error) {
	active, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(l.ctx, cancel)
	defer stop()
	a, err := gonet.DialContextTCP(active, l.ends[0].s, l.ends[1].addr, ipv4.ProtocolNumber)
	if err != nil {
		return nil, nil, err
	}
	abort := context.AfterFunc(active, func() { l.listener.Close() })
	b, err := l.listener.Accept()
	if !abort() || err != nil {
		a.Close()
		if b != nil {
			b.Close()
		}
		return nil, nil, net.ErrClosed
	}
	return a, b, nil
}
