// SPDX-License-Identifier: MIT
// Run against a private, patched engine export. No socket and no credentials.
package main

import (
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	"golang.zx2c4.com/wireguard/conn/bindtest"
	"golang.zx2c4.com/wireguard/device"
)

// Count lifecycle events by fixed format only. Never format arguments.
func TestPacketFlowWorkerLifecycle(t *testing.T) {
	for _, limited := range []bool{true, false} {
		f, err := newPacketFlowTUN(1420)
		if err != nil {
			t.Fatal(err)
		}
		cpus := runtime.NumCPU()
		data := cpus
		var restored atomic.Int32
		if limited {
			f.restoreScheduler = func() { restored.Add(1) }
			data = min(2, cpus)
		}
		var started, stopped [3]atomic.Int32
		forWorker := func(format string, _ ...any) {
			switch format {
			case "Routine: encryption worker %d - started":
				started[0].Add(1)
			case "Routine: decryption worker %d - started":
				started[1].Add(1)
			case "Routine: handshake worker %d - started":
				started[2].Add(1)
			case "Routine: encryption worker %d - stopped":
				stopped[0].Add(1)
			case "Routine: decryption worker %d - stopped":
				stopped[1].Add(1)
			case "Routine: handshake worker %d - stopped":
				stopped[2].Add(1)
			}
		}
		logger := &device.Logger{Verbosef: forWorker, Errorf: device.DiscardLogf}
		d := device.NewDevice(f, bindtest.NewChannelBinds()[0], logger)
		done := make(chan struct{})
		go func() { d.Close(); d.Close(); close(done) }()
		select {
		case <-done:
		case <-time.After(5 * time.Second):
			t.Fatal("shutdown did not finish")
		}
		deadline := time.Now().Add(3 * time.Second)
		for i, want := range []int{data, data, cpus} {
			for int(stopped[i].Load()) < want && time.Now().Before(deadline) {
				time.Sleep(time.Millisecond)
			}
			if int(started[i].Load()) != want || int(stopped[i].Load()) != want {
				t.Fatalf("limited=%t group=%d started=%d stopped=%d want=%d", limited, i, started[i].Load(), stopped[i].Load(), want)
			}
		}
		if (limited && restored.Load() != 1) || (!limited && restored.Load() != 0) {
			t.Fatal("incorrect restoration")
		}
	}
}
