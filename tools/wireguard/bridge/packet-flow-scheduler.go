//go:build darwin && go1.25

// SPDX-License-Identifier: MIT
package main

import (
	"os"
	"runtime"
	"strings"
)

// The extension has one Go engine. Additional parallelism for a single peer
// increases scheduler handoffs and per-processor pool retention (MG-PERF-06/07).
const singlePeerParallelism = 5
const unmodifiedParallelismLimit = 6

// Called only after winning the engine slot, before publishing the TUN.
// The owner calls the returned function once, even if startup fails.
func configurePacketFlowScheduler(settings string) func() {
	current := runtime.GOMAXPROCS(0)
	if _, explicit := os.LookupEnv("GOMAXPROCS"); explicit || current != runtime.NumCPU() || current <= unmodifiedParallelismLimit {
		return nil
	}
	if strings.Count(settings, "public_key=") != 1 {
		return nil
	}
	runtime.GOMAXPROCS(singlePeerParallelism)
	return func() {
		if runtime.GOMAXPROCS(0) == singlePeerParallelism {
			runtime.SetDefaultGOMAXPROCS()
		}
	}
}
