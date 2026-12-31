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
	mu       sync.Mutex
	changed  *sync.Cond
	packets  [packetFlowQueueCapacity][]byte
	head     int
	count    int
	spares   int // cleared slots immediately following the count live packets
	mtu      int
	closed   bool
	reserved bool // head belongs to an in-progress readTUN, never to the spare list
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
	if len(packets) > packetFlowBatchLimit {
		return 0, io.ErrShortWrite
	}
	// A reader can finish removing the previous group while we validate this
	// one. The MTU is immutable. Never spin or wait on the system callback.
	locked := q.mu.TryLock()
	var valid [packetFlowBatchLimit]bool
	for i, packet := range packets {
		valid[i] = validPacketFlowIP(packet, q.mtu)
	}
	if !locked && !q.mu.TryLock() {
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
	for i, p := range packets {
		if valid[i] {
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

// Only the Go TUN reader may lend its destination. On an empty queue there
// are no spares. The next append fits in this slot without allocating, and
// counts toward capacity until this reader removes it. No native pointer
// is stored here, and the slot is never available to another reader.
func (q *packetFlowQueue) readTUN(destination []byte) (int, error) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.count != 0 || q.reserved || len(destination) < q.mtu {
		var size [1]uint16
		_, err := q.readLocked(destination, size[:])
		return int(size[0]), err
	}
	if q.closed {
		return 0, io.EOF
	}
	q.reserved = true
	q.packets[q.head] = destination[:0:q.mtu]
	for !q.closed && q.count == 0 {
		q.changed.Wait()
	}
	q.reserved = false
	if q.closed {
		return 0, io.EOF // close already removed the slot
	}
	n := len(q.packets[q.head])
	q.packets[q.head] = nil
	q.head = (q.head + 1) % len(q.packets)
	q.count--
	if q.count != 0 {
		q.changed.Broadcast() // other readers, or writers if the ring was full
	}
	return n, nil
}

// Wait only for the first packet. Copy whole packets in FIFO order and leave
// the next one pending if either the byte buffer or the size table is full.
func (q *packetFlowQueue) readBatch(destination []byte, sizes []uint16) (int, error) {
	if len(sizes) == 0 {
		return 0, io.ErrShortBuffer
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.readLocked(destination, sizes)
}

func (q *packetFlowQueue) readLocked(destination []byte, sizes []uint16) (int, error) {
	for !q.closed && (q.count == 0 || q.reserved) {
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
	q.reserved = false
	q.spares = 0
	for index := range q.packets {
		q.packets[index] = nil
	}
	q.count = 0
	q.changed.Broadcast()
}
