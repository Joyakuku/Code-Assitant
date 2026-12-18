package main

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"
)

func testInput(t *testing.T) *inputPipe {
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	p := &inputPipe{ctx: ctx, cancel: cancel, writes: make(chan inputWrite, 4)}
	if p.status("") != "opening" || !p.confirm("0,0") {
		t.Fatal("missing handshake")
	}
	return p
}

func TestInputQueueAndAcknowledgementOrder(t *testing.T) {
	p := testInput(t)
	for i := 1; i <= 4; i++ {
		if p.status(fmt.Sprintf(`[%d,"move",2,3,111]`, i)) != "0,0,0" {
			t.Fatal(i)
		}
	}
	if p.status(`[5,"move",1,1,1]`) != "invalid" || p.confirm("2,1") || p.confirm("1,-1") {
		t.Fatal("window")
	}
	for i := 1; i <= 4; i++ {
		cmd := <-p.writes
		if !strings.HasPrefix(cmd.wire, fmt.Sprintf("[%d,", i)) || time.Until(cmd.until) <= 0 ||
			!p.confirm(fmt.Sprintf("%d,13", i)) || p.confirm(fmt.Sprintf("%d,13", i)) {
			t.Fatal("order", i)
		}
	}
	if !strings.HasPrefix(p.status(""), "4,") || p.status(`[4,"move",1,1,1]`) != "invalid" {
		t.Fatal("replay")
	}
	p.cancel()
	if p.status("") != "closed" || p.confirm("5,1") {
		t.Fatal("cancel")
	}
}

func TestInputLateAckAndUnpolledTimeout(t *testing.T) {
	p := testInput(t)
	p.status(`[1,"left",0,0,111]`)
	p.mu.Lock()
	p.pending[0] = time.Now().Add(-inputTimeout)
	p.mu.Unlock()
	if p.confirm("1,1") || p.ctx.Err() == nil {
		t.Fatal("late ACK revived channel")
	}
	p = testInput(t)
	p.status(`[1,"move",2,3,111]`)
	select {
	case <-p.ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("polling was required to expire a command")
	}
}
