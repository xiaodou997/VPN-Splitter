// SPDX-License-Identifier: MIT
package main

import (
	"encoding/binary"
	"errors"
	"io"
	"sync"
)

// Each direction retains at most 32 MTU-sized IP packets. A blocked producer
// owns at most one additional caller buffer; no per-packet goroutines are created.
// Close discards queued plaintext and wakes all waiters. This is not zeroization.
const packetFlowQueueCapacity = 32
const packetFlowBatchLimit = 8

var errPacketFlowInput = errors.New("invalid packet flow input")

func validPacketFlowIP(packet []byte, mtu int) bool {
	if len(packet) < 20 || len(packet) > mtu {
		return false
	}
	if packet[0]>>4 == 6 {
		return len(packet) >= 40 && int(binary.BigEndian.Uint16(packet[4:6])) == len(packet)-40
	}
	if packet[0]>>4 != 4 {
		return false
	}
	header := int(packet[0]&15) * 4
	return header >= 20 && header <= len(packet) && int(binary.BigEndian.Uint16(packet[2:4])) == len(packet)
}

type packetFlowQueue struct {
	mu      sync.Mutex
	changed *sync.Cond
	packets [packetFlowQueueCapacity][]byte
	head    int
	count   int
	spares  int // cleared slots immediately following the count live packets
	mtu     int
	closed  bool
}

func newPacketFlowQueue(mtu int) (*packetFlowQueue, error) {
	if mtu < 576 || mtu > 65535 {
		return nil, errPacketFlowInput
	}
	q := &packetFlowQueue{mtu: mtu}
	q.changed = sync.NewCond(&q.mu)
	return q, nil
}

// put copies before returning, never retains a C/Swift-owned pointer. Backpressure
// is bounded in memory, not in time: callers must close to cancel blocked I/O.
func (q *packetFlowQueue) put(packet []byte) error {
	if !validPacketFlowIP(packet, q.mtu) {
		return errPacketFlowInput
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	for !q.closed && q.count == len(q.packets) {
		q.changed.Wait()
	}
	if q.closed {
		return io.ErrClosedPipe
	}
	q.appendLocked(packet)
	return nil
}

// Only accept the group if it fits in full. On backpressure the caller can
// retry on its worker without repeating any successful writes.
func (q *packetFlowQueue) tryPutBatch(packets [][]byte) (int, error) {
	if !q.mu.TryLock() {
		return 0, io.ErrShortWrite
	}
	defer q.mu.Unlock()
	if q.closed {
		return 0, io.ErrClosedPipe
	}
	if len(packets) > len(q.packets)-q.count {
		return 0, io.ErrShortWrite
	}
	sent := 0
	for _, p := range packets {
		if validPacketFlowIP(p, q.mtu) {
			q.appendLocked(p)
			sent += len(p)
		}
	}
	return sent, nil
}

func (q *packetFlowQueue) appendLocked(packet []byte) {
	tail := (q.head + q.count) % len(q.packets)
	storage := q.packets[tail]
	if q.spares > 0 {
		q.spares--
	}
	if storage != nil && cap(storage) < len(packet) {
		// Start fresh rather than growing a smaller slot beyond the MTU.
		storage = nil
		q.packets[tail] = nil
	}
	storage = append(storage[:0], packet...)
	q.packets[tail] = storage[:len(storage):min(cap(storage), q.mtu)]
	q.count++
	if q.count == 1 {
		q.changed.Broadcast() // readers only wait on an empty queue
	}
}

// A too-small destination does not consume the pending packet.
func (q *packetFlowQueue) read(destination []byte) (int, error) {
	var size [1]uint16
	_, err := q.readBatch(destination, size[:])
	return int(size[0]), err
}

// Wait only for the first packet. Copy whole packets in FIFO order and leave
// the next one pending if either the byte buffer or the size table is full.
func (q *packetFlowQueue) readBatch(destination []byte, sizes []uint16) (int, error) {
	if len(sizes) == 0 {
		return 0, io.ErrShortBuffer
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	for !q.closed && q.count == 0 {
		q.changed.Wait()
	}
	if q.closed {
		return 0, io.EOF
	}
	if len(destination) < len(q.packets[q.head]) {
		return 0, io.ErrShortBuffer
	}
	wasFull := q.count == len(q.packets)
	n := 0
	for q.count > 0 && n < len(sizes) {
		packet := q.packets[q.head]
		if len(packet) > len(destination) {
			break
		}
		copy(destination, packet)
		destination = destination[len(packet):]
		sizes[n] = uint16(len(packet))
		n++
		q.packets[q.head] = nil
		q.head = (q.head + 1) % len(q.packets)
		q.count--
		q.recycle(packet)
	}
	if wasFull {
		q.changed.Broadcast() // producers only wait on a full queue
	}
	return n, nil
}

// Reuse at most one batch, and never more slots than the remaining backlog.
// Each read frees one slot, so at most one spare needs to be dropped per read.
func (q *packetFlowQueue) recycle(packet []byte) {
	end := q.head + q.count + q.spares
	if q.spares > q.count {
		q.packets[(end-1)%len(q.packets)] = nil
		q.spares--
	} else if q.spares < q.count && q.spares < packetFlowBatchLimit {
		clear(packet)
		q.packets[end%len(q.packets)] = packet[:0]
		q.spares++
	}
}

func (q *packetFlowQueue) close() {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.closed = true
	q.spares = 0
	for index := range q.packets {
		q.packets[index] = nil
	}
	q.count = 0
	q.changed.Broadcast()
}
