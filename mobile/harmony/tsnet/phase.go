package main

import "C"
import "time"

// Wakeups carry no state or authority. Capture the revision before reading
// status so transitions between reading and registering cannot be lost.
func notifyPhaseLocked() {
	state.revision++
	if state.changed != nil {
		close(state.changed)
		state.changed = nil
	}
}

//export BridgePhaseRevision
func BridgePhaseRevision() C.longlong {
	state.Lock()
	defer state.Unlock()
	return C.longlong(state.revision)
}

//export BridgeWaitPhase
func BridgeWaitPhase(revision C.longlong, millis C.int) {
	if millis <= 0 || millis > 1000 {
		return
	}
	state.Lock()
	if state.revision != int64(revision) {
		state.Unlock()
		return
	}
	if state.changed == nil {
		state.changed = make(chan struct{})
	}
	wake := state.changed
	state.Unlock()
	timer := time.NewTimer(time.Duration(millis) * time.Millisecond)
	defer timer.Stop()
	select {
	case <-wake:
	case <-timer.C:
	}
}
