//go:build darwin && go1.25

// SPDX-License-Identifier: MIT
package main

import (
	"os"
	"runtime"
	"sync"
	"testing"
)

func TestSchedulerHonorsExplicitAndMultiplePeers(t *testing.T) {
	const one = "private_key=fixture\npublic_key=one\n"
	t.Setenv("GOMAXPROCS", "12")
	original := runtime.GOMAXPROCS(0)
	if configurePacketFlowScheduler(one) != nil {
		t.Fatal("explicit setting changed")
	}
	if err := os.Unsetenv("GOMAXPROCS"); err != nil {
		t.Fatal(err)
	}
	for _, settings := range []string{"", one + "public_key=two\n"} {
		if configurePacketFlowScheduler(settings) != nil {
			t.Fatal("changed scheduler outside a single-peer session")
		}
	}
	runtime.GOMAXPROCS(2)
	defer runtime.GOMAXPROCS(original)
	if configurePacketFlowScheduler(one) != nil || runtime.GOMAXPROCS(0) != 2 {
		t.Fatal("overrode a local limit")
	}
}

func TestSchedulerRestoresDefaultOnlyWhileOwned(t *testing.T) {
	t.Setenv("GOMAXPROCS", "")
	if err := os.Unsetenv("GOMAXPROCS"); err != nil {
		t.Fatal(err)
	}
	original := runtime.GOMAXPROCS(0)
	defer runtime.GOMAXPROCS(original)
	runtime.SetDefaultGOMAXPROCS()
	initial := runtime.GOMAXPROCS(0)
	for _, changed := range []bool{false, true} {
		flow, err := newPacketFlowTUN(1420)
		if err != nil {
			t.Fatal(err)
		}
		flow.restoreScheduler = configurePacketFlowScheduler("public_key=one\n")
		live, dataWorkers := initial, 0
		if initial > unmodifiedParallelismLimit && initial == runtime.NumCPU() {
			live, dataWorkers = singlePeerParallelism, 2
		}
		if flow.PacketFlowDataWorkers() != dataWorkers {
			t.Fatal("wrong data worker policy")
		}
		if runtime.GOMAXPROCS(0) != live {
			t.Fatal("unexpected live limit")
		}
		want := initial
		if changed {
			want = 2
			runtime.GOMAXPROCS(want)
		}
		var workers sync.WaitGroup
		for range 8 {
			workers.Add(1)
			go func() { defer workers.Done(); flow.Close() }()
		}
		workers.Wait()
		if runtime.GOMAXPROCS(0) != want {
			t.Fatal("wrong restoration after close")
		}
	}
}
