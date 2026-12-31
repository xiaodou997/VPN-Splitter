//go:build !darwin || !go1.25

// SPDX-License-Identifier: MIT
package main

// Keep the platform-independent test doubles usable with older Go versions.
func configurePacketFlowScheduler(_ string) func() { return nil }
