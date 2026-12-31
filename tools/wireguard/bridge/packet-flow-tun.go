// SPDX-License-Identifier: MIT
package main

import (
	"os"
	"sync"

	"golang.zx2c4.com/wireguard/tun"
)

// An in-process tun.Device backed by the SAME NEPacketTunnelProvider.packetFlow.
// It does not open a TUN, create an interface, configure routes, or borrow any fd.
// The name is an internal engine label, never an OS interface/ownership claim.
type packetFlowTUN struct {
	input, output    *packetFlowQueue
	events           chan tun.Event
	mtu              int
	once             sync.Once
	restoreScheduler func()
}

var _ tun.Device = (*packetFlowTUN)(nil)

func newPacketFlowTUN(mtu int) (*packetFlowTUN, error) {
	input, err := newPacketFlowQueue(mtu)
	if err != nil {
		return nil, err
	}
	output, err := newPacketFlowQueue(mtu)
	if err != nil {
		input.close()
		return nil, err
	}
	result := &packetFlowTUN{input: input, output: output, mtu: mtu, events: make(chan tun.Event, 1)}
	result.events <- tun.EventUp
	return result, nil
}

func (t *packetFlowTUN) File() *os.File           { return nil }
func (t *packetFlowTUN) Name() (string, error)    { return "vpnsplitter-packet-flow", nil }
func (t *packetFlowTUN) MTU() (int, error)        { return t.mtu, nil }
func (t *packetFlowTUN) BatchSize() int           { return 1 }
func (t *packetFlowTUN) Events() <-chan tun.Event { return t.events }

// The pinned packetFlow build consults this once, before starting workers.
// Only the owner of the single-peer scheduler limit opts in. Zero leaves
// the engine's defaults intact. Handshake concurrency is independent.
func (t *packetFlowTUN) PacketFlowDataWorkers() int {
	if t.restoreScheduler == nil {
		return 0
	}
	return 2
}

// The engine may offer more buffers than one packet needs (its socket side decides).
func (t *packetFlowTUN) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	if len(bufs) < 1 || len(sizes) < len(bufs) || offset < 0 || offset > len(bufs[0]) {
		return 0, errPacketFlowInput
	}
	sizes[0] = 0
	n, err := t.input.readTUN(bufs[0][offset:])
	if err != nil {
		return 0, err
	}
	sizes[0] = n
	return 1, nil
}
func (t *packetFlowTUN) Write(bufs [][]byte, offset int) (int, error) {
	if len(bufs) == 0 {
		return 0, errPacketFlowInput
	}
	written := 0
	var failure error
	for _, buf := range bufs {
		if offset < 0 || offset > len(buf) {
			return written, errPacketFlowInput
		}
		// One packet this tunnel does not carry must not lose the rest of the batch.
		if err := t.output.put(buf[offset:]); err == errPacketFlowInput {
			failure = err
		} else if err != nil {
			return written, err
		} else {
			written++
		}
	}
	return written, failure
}
func (t *packetFlowTUN) Close() error {
	t.once.Do(func() {
		t.input.close()
		t.output.close()
		close(t.events)
		if t.restoreScheduler != nil {
			t.restoreScheduler()
		}
	})
	return nil
}
