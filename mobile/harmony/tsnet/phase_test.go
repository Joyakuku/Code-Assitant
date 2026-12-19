package main

import (
	"testing"
	"time"
)

func TestPhaseWake(t *testing.T) {
	revision := BridgePhaseRevision()
	done := make(chan struct{})
	go func() { BridgeWaitPhase(revision, 1000); close(done) }()
	state.Lock()
	notifyPhaseLocked()
	state.Unlock()
	select {
	case <-done:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("transition lost")
	}
	start := time.Now()
	BridgeWaitPhase(revision, 1000)
	if time.Since(start) > 500*time.Millisecond {
		t.Fatal("late waiter missed revision")
	}
	BridgeWaitPhase(BridgePhaseRevision(), 5)
	if time.Since(start) < 5*time.Millisecond {
		t.Fatal("premature wake")
	}
}
