package probe

import (
	"context"
	"io"
	"net"
	"testing"
	"time"
)

func TestRoundTrip(t *testing.T) {
	for _, index := range []int{0, 1, 4, 7} {
		ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
		l, err := New(ctx, index, 0)
		if err != nil {
			t.Fatal(err)
		}
		a, b, err := l.Pair(ctx)
		if err != nil {
			t.Fatal(err)
		}
		go func() { io.Copy(b, b); b.Close() }()
		a.SetDeadline(time.Now().Add(4 * time.Second))
		start := time.Now()
		if _, err = a.Write([]byte("test")); err != nil {
			t.Fatal(err)
		}
		var buf [4]byte
		if _, err = io.ReadFull(a, buf[:]); err != nil || string(buf[:]) != "test" {
			t.Fatal(err)
		}
		elapsed := time.Since(start)
		if elapsed < time.Duration(Profiles[index].RTT-11)*time.Millisecond {
			t.Fatal("too fast", elapsed)
		}
		t.Log(index, elapsed, l.Stats())
		if l.Wave(8) != (index == 7) || l.Wave(2) {
			t.Fatal("profile isolation")
		}
		a.Close()
		cancel()
		l.Close()
		l.Close()
		if l.Stats()[0] == 0 || l.Stats()[3] == 0 {
			t.Fatal("no packets")
		}
	}
}
func TestAbort(t *testing.T) {
	for _, bad := range []int{-1, 10} {
		if _, err := New(context.Background(), bad, 0); err == nil {
			t.Fatal(bad)
		}
	}
	l, err := New(context.Background(), 6, 0)
	if err != nil {
		t.Fatal(err)
	}
	ready := make(chan error, 1)
	go func() {
		a, b, err := l.Pair(context.Background())
		if a != nil || b != nil {
			ready <- net.ErrClosed
			return
		}
		ready <- err
	}()
	time.Sleep(10 * time.Millisecond)
	l.Close()
	select {
	case err := <-ready:
		if err == nil {
			t.Fatal("uncancelled")
		}
	case <-time.After(time.Second):
		t.Fatal("blocked")
	}
}
