// SPDX-License-Identifier: MIT
// Test process only. Record the last packet's milestones for batches of eight.
package main

// #include <time.h>
import "C"
import (
	"encoding/json"
	"os"
	"sync/atomic"

	"golang.zx2c4.com/wireguard/conn"
)

const traceBatches = 16384 + 32

type stamps struct {
	count atomic.Uint32
	ns    [traceBatches]uint64
}

var timeline [8]stamps

// CLOCK_UPTIME_RAW and the macOS driver use the same uptime clock. The
// driver checks the order and counts before publishing any measurements.
func record(stage int) {
	s := &timeline[stage]
	n := s.count.Add(1)
	if n%8 == 0 {
		s.ns[n/8-1] = uint64(C.clock_gettime_nsec_np(C.CLOCK_UPTIME_RAW))
	}
}

type tracingTUN struct {
	*packetFlowTUN
	read, write int
}

func (t tracingTUN) Read(b [][]byte, s []int, offset int) (int, error) {
	n, err := t.packetFlowTUN.Read(b, s, offset)
	if n == 1 && err == nil {
		record(t.read)
	}
	return n, err
}

func (t tracingTUN) Write(b [][]byte, offset int) (int, error) {
	if len(b) == 1 {
		record(t.write)
	}
	return t.packetFlowTUN.Write(b, offset)
}

// A 1420-byte synthetic IP packet fills the MTU, plus 32 bytes of transport
// framing. Filter by length only so setup and keepalives do not advance counts.
type tracingBind struct {
	conn.Bind
	send, recv int
}

func (b tracingBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	fns, p, err := b.Bind.Open(port)
	if err != nil {
		return nil, p, err
	}
	for i, f := range fns {
		fns[i] = func(bufs [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
			n, err := f(bufs, sizes, eps)
			if n == 1 && err == nil && sizes[0] == 1452 {
				record(b.recv)
			}
			return n, err
		}
	}
	return fns, p, nil
}

func (b tracingBind) Send(bufs [][]byte, ep conn.Endpoint) error {
	if len(bufs) == 1 && len(bufs[0]) == 1452 {
		record(b.send)
	}
	return b.Bind.Send(bufs, ep)
}

func writeTrace() {
	out := json.NewEncoder(os.Stderr)
	for i := range timeline {
		s := &timeline[i]
		if s.count.Load() != traceBatches*8 {
			panic("trace count mismatch")
		}
		if err := out.Encode(s.ns[32:]); err != nil {
			panic("cannot write trace")
		}
	}
}
