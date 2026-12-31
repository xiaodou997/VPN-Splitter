// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/binary"
	"io"
	"sync"
	"testing"
	"time"
)

func flowPacket(length int, value byte) []byte {
	p := make([]byte, length)
	p[0] = 0x45
	binary.BigEndian.PutUint16(p[2:4], uint16(length))
	for i := 20; i < length; i++ {
		p[i] = value
	}
	return p
}
func flowQueue(t *testing.T) *packetFlowQueue {
	t.Helper()
	q, err := newPacketFlowQueue(1420)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(q.close)
	return q
}
func waitFlow(t *testing.T, finished <-chan error) error {
	t.Helper()
	select {
	case err := <-finished:
		return err
	case <-time.After(2 * time.Second):
		t.Fatal("worker did not settle")
		return nil
	}
}
func TestFlowMTUBounds(t *testing.T) {
	for _, n := range []int{-1, 0, 575, 65536} {
		if _, err := newPacketFlowQueue(n); err == nil {
			t.Fatal("accepted invalid MTU")
		}
	}
	for _, n := range []int{576, 1420, 65535} {
		q, err := newPacketFlowQueue(n)
		if err != nil {
			t.Fatal(err)
		}
		q.close()
	}
}
func TestFlowCopiesInputAndOutput(t *testing.T) {
	q := flowQueue(t)
	p := flowPacket(64, 7)
	expected := append([]byte(nil), p...)
	if err := q.put(p); err != nil {
		t.Fatal(err)
	}
	p[20] = 99
	out := make([]byte, 1420)
	n, err := q.read(out)
	if err != nil || !bytes.Equal(out[:n], expected) {
		t.Fatal("not an isolated copy")
	}
	out[20] = 88
	if q.count != 0 || q.packets[0] != nil {
		t.Fatal("consumed plaintext retained")
	}
}
func TestFlowRejectsMalformedPackets(t *testing.T) {
	q := flowQueue(t)
	cases := [][]byte{nil, make([]byte, 19), flowPacket(1421, 0)}
	for _, mutate := range []func([]byte){func(p []byte) { p[0] = 0x75 }, func(p []byte) { p[0] = 0x60; p[5] = 1 }, func(p []byte) { p[0] = 0x44 }, func(p []byte) { p[0] = 0x4f }, func(p []byte) { p[3]++ }} {
		p := flowPacket(40, 1)
		mutate(p)
		cases = append(cases, p)
	}
	for _, p := range cases {
		if q.put(p) == nil {
			t.Fatal("malformed packet accepted")
		}
	}
	if q.count != 0 {
		t.Fatal("invalid input changed queue")
	}
}
func TestFlowTakesIPv6(t *testing.T) {
	q := flowQueue(t)
	p := make([]byte, 60)
	p[0], p[5] = 0x60, 20
	if err := q.put(p); err != nil {
		t.Fatal(err)
	}
	out := make([]byte, 60)
	if n, err := q.read(out); err != nil || n != 60 || !bytes.Equal(out, p) {
		t.Fatal("packet changed")
	}
	if q.put(p[:39]) == nil || q.put(p[:59]) == nil {
		t.Fatal("cut packet accepted")
	}
}
func TestFlowIPv4Options(t *testing.T) {
	q := flowQueue(t)
	p := flowPacket(64, 8)
	p[0] = 0x46
	if err := q.put(p); err != nil {
		t.Fatal(err)
	}
}
func TestFlowShortReadDoesNotConsume(t *testing.T) {
	q := flowQueue(t)
	p := flowPacket(64, 8)
	_ = q.put(p)
	if _, err := q.read(make([]byte, 63)); err != io.ErrShortBuffer {
		t.Fatal(err)
	}
	out := make([]byte, 64)
	n, err := q.read(out)
	if err != nil || n != 64 || !bytes.Equal(out, p) {
		t.Fatal("short buffer consumed packet")
	}
}
func TestFlowFIFOAndRingWrap(t *testing.T) {
	q := flowQueue(t)
	for round := 0; round < 5; round++ {
		for i := 0; i < packetFlowQueueCapacity; i++ {
			_ = q.put(flowPacket(64, byte(i)))
		}
		for i := 0; i < packetFlowQueueCapacity; i++ {
			p := make([]byte, 64)
			_, err := q.read(p)
			if err != nil || p[20] != byte(i) {
				t.Fatal("order changed")
			}
		}
	}
}
func TestFlowCloseUnblocksReader(t *testing.T) {
	q := flowQueue(t)
	done := make(chan error, 1)
	go func() { _, err := q.read(make([]byte, 1420)); done <- err }()
	q.close()
	if err := waitFlow(t, done); err != io.EOF {
		t.Fatal(err)
	}
}
func TestFlowCloseUnblocksFullWriter(t *testing.T) {
	q := flowQueue(t)
	for i := 0; i < packetFlowQueueCapacity; i++ {
		_ = q.put(flowPacket(64, 0))
	}
	done := make(chan error, 1)
	go func() { done <- q.put(flowPacket(64, 7)) }()
	q.close()
	if err := waitFlow(t, done); err != io.ErrClosedPipe {
		t.Fatal(err)
	}
}
func TestFlowBackpressureResumesAfterRead(t *testing.T) {
	q := flowQueue(t)
	for i := 0; i < packetFlowQueueCapacity; i++ {
		_ = q.put(flowPacket(64, 0))
	}
	done := make(chan error, 1)
	go func() { done <- q.put(flowPacket(64, 7)) }()
	select {
	case <-done:
		t.Fatal("capacity was not enforced")
	case <-time.After(10 * time.Millisecond):
	}
	_, _ = q.read(make([]byte, 64))
	if err := waitFlow(t, done); err != nil {
		t.Fatal(err)
	}
}
func TestFlowCloseDiscardsAndCannotRestart(t *testing.T) {
	q := flowQueue(t)
	_ = q.put(flowPacket(64, 7))
	q.close()
	q.close()
	if q.put(flowPacket(64, 1)) != io.ErrClosedPipe {
		t.Fatal("queue reopened")
	}
	if _, err := q.read(make([]byte, 64)); err != io.EOF {
		t.Fatal("closed queue emitted packet")
	}
	for _, p := range q.packets {
		if p != nil {
			t.Fatal("plaintext reference retained")
		}
	}
}
func TestFlowConcurrentProducersAndConsumer(t *testing.T) {
	q := flowQueue(t)
	var writers sync.WaitGroup
	for i := 0; i < 8; i++ {
		writers.Add(1)
		go func(value byte) {
			defer writers.Done()
			for j := 0; j < 80; j++ {
				if err := q.put(flowPacket(64, value)); err != nil {
					t.Error(err)
					return
				}
			}
		}(byte(i))
	}
	counts := [8]int{}
	for i := 0; i < 640; i++ {
		p := make([]byte, 1420)
		n, err := q.read(p)
		if err != nil || n != 64 || p[20] >= 8 {
			t.Fatal("corrupt packet")
		}
		counts[p[20]]++
	}
	writers.Wait()
	for _, count := range counts {
		if count != 80 {
			t.Fatal("packet loss")
		}
	}
}
func TestFlowConcurrentCloseAndIO(t *testing.T) {
	q := flowQueue(t)
	var workers sync.WaitGroup
	for i := 0; i < 16; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for q.put(flowPacket(64, 1)) == nil {
			}
		}()
	}
	for i := 0; i < 8; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for {
				if _, err := q.read(make([]byte, 1420)); err != nil {
					return
				}
			}
		}()
	}
	q.close()
	workers.Wait()
}

func TestFlowBatchKeepsWholePackets(t *testing.T) {
	q := flowQueue(t)
	packets := [][]byte{flowPacket(60, 7), flowPacket(1420, 8), flowPacket(80, 9)}
	for _, p := range packets {
		if err := q.put(p); err != nil {
			t.Fatal(err)
		}
	}
	dst := make([]byte, 1420)
	var sizes [packetFlowBatchLimit]uint16
	if _, err := q.readBatch(dst, nil); err != io.ErrShortBuffer {
		t.Fatal("missing table accepted")
	}
	for _, p := range packets {
		if _, err := q.readBatch(dst[:len(p)-1], sizes[:]); err != io.ErrShortBuffer {
			t.Fatal("short destination accepted")
		}
		n, err := q.readBatch(dst, sizes[:])
		if err != nil || n != 1 || int(sizes[0]) != len(p) || !bytes.Equal(dst[:len(p)], p) {
			t.Fatal("partial, missing, or reordered packet")
		}
	}
}

func TestFlowBatchWrapAndStorage(t *testing.T) {
	q := flowQueue(t)
	var pending [][]byte
	// Repeatedly fill, then drain in variable batches across the end of the ring.
	// Alternate between bigger and smaller packets to exercise recycled storage.
	lengths := []int{64, 80, 128, 20, 40, 60, 56, 64, 60, 1420, 1379, 20, 512}
	dst := make([]byte, 1420)
	var sizes [packetFlowBatchLimit]uint16
	next := 0
	for round := 0; round <= 5*packetFlowQueueCapacity; round++ {
		for len(pending) < packetFlowQueueCapacity {
			p := flowPacket(lengths[next%len(lengths)], byte(next))
			next++
			pending = append(pending, p)
			if err := q.put(p); err != nil {
				t.Fatal(err)
			}
		}
		for len(pending) > round%packetFlowQueueCapacity {
			limit := 1 + (round+len(pending))%len(sizes)
			n, err := q.readBatch(dst, sizes[:limit])
			if err != nil || n <= 0 || n > limit || n > len(pending) {
				t.Fatal("invalid batch size")
			}
			used := 0
			for i, p := range pending[:n] {
				if int(sizes[i]) != len(p) || !bytes.Equal(dst[used:used+len(p)], p) {
					t.Fatal("framing or order changed")
				}
				used += len(p)
			}
			pending = pending[n:]
			if n < limit && len(pending) > 0 && used+len(pending[0]) <= len(dst) {
				t.Fatal("left a ready packet behind")
			}
			if q.count != len(pending) || q.spares > q.count || q.spares > packetFlowBatchLimit || q.count+q.spares > len(q.packets) {
				t.Fatal("storage bound exceeded")
			}
			for i := q.count; i < len(q.packets); i++ {
				p := q.packets[(q.head+i)%len(q.packets)]
				if i < q.count+q.spares {
					if len(p) != 0 || cap(p) == 0 || cap(p) > q.mtu || !bytes.Equal(p[:cap(p)], make([]byte, cap(p))) {
						t.Fatal("uncleared spare")
					}
				} else if p != nil {
					t.Fatal("storage retained past backlog")
				}
			}
		}
	}
}

func TestFlowBatchMaximumMTUAndClose(t *testing.T) {
	q, err := newPacketFlowQueue(65535)
	if err != nil {
		t.Fatal(err)
	}
	defer q.close()
	dst := make([]byte, 65535)
	var sizes [packetFlowBatchLimit]uint16
	p := flowPacket(65535, 1)
	for i := 0; i < 2; i++ {
		if err := q.put(p); err != nil {
			t.Fatal(err)
		}
	}
	n, err := q.readBatch(dst, sizes[:])
	if err != nil || n != 1 || sizes[0] != 65535 || !bytes.Equal(dst, p) || q.spares != 1 {
		t.Fatal("maximum packet lost")
	}
	q.close()
	if _, err := q.readBatch(dst, sizes[:]); err != io.EOF {
		t.Fatal("read past close")
	}
	for _, p := range q.packets {
		if p != nil {
			t.Fatal("storage retained on close")
		}
	}
}

func TestFlowTryBatchCopiesOnlyValidPackets(t *testing.T) {
	q := flowQueue(t)
	bad := flowPacket(64, 3)
	bad[3]++
	v6 := make([]byte, 60)
	v6[0], v6[5] = 0x60, 20
	packets := [][]byte{flowPacket(1420, 1), bad, v6, flowPacket(20, 0)}
	want := bytes.Join([][]byte{packets[0], v6, packets[3]}, nil)
	n, err := q.tryPutBatch(packets)
	if err != nil || n != len(want) || q.count != 3 {
		t.Fatal("incorrect admission or byte count")
	}
	for _, p := range packets {
		clear(p)
	}
	out := make([]byte, len(want))
	var sizes [3]uint16
	if n, err := q.readBatch(out, sizes[:]); n != 3 || err != nil || sizes != [3]uint16{1420, 60, 20} || !bytes.Equal(out, want) {
		t.Fatal("borrowed storage, order or framing changed")
	}
}

func TestFlowTryBatchRefusesWithoutPartialWrites(t *testing.T) {
	q := flowQueue(t)
	batch := [][]byte{flowPacket(64, 100), flowPacket(64, 101)}
	q.mu.Lock()
	n, err := q.tryPutBatch(batch)
	q.mu.Unlock()
	if n != 0 || err != io.ErrShortWrite || q.count != 0 {
		t.Fatal("contended queue took a packet")
	}
	for i := 0; i < packetFlowQueueCapacity-1; i++ {
		if err := q.put(flowPacket(64, byte(i))); err != nil {
			t.Fatal(err)
		}
	}
	if n, err := q.tryPutBatch(batch); n != 0 || err != io.ErrShortWrite || q.count != packetFlowQueueCapacity-1 {
		t.Fatal("capacity failure left a partial batch")
	}
	dst := make([]byte, 64)
	if _, err := q.read(dst); err != nil || dst[20] != 0 {
		t.Fatal("lost head")
	}
	if n, err := q.tryPutBatch(batch); n != 128 || err != nil {
		t.Fatal("exact fit failed")
	}
	for i := 1; i < packetFlowQueueCapacity+1; i++ {
		want := i
		if i >= packetFlowQueueCapacity-1 {
			want = 100 + i - (packetFlowQueueCapacity - 1)
		}
		if n, err := q.read(dst); err != nil || n != 64 || int(dst[20]) != want {
			t.Fatal("retry changed FIFO across wrap")
		}
	}
	q.close()
	if n, err := q.tryPutBatch(batch); err != io.ErrClosedPipe || n != 0 {
		t.Fatal("closed queue accepted a batch")
	}
}

// Wait for the reader to release the mutex, without guessing at scheduling.
func waitForTUNSlot(t *testing.T, q *packetFlowQueue, destination []byte) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		q.mu.Lock()
		p, reserved := q.packets[q.head], q.reserved
		q.mu.Unlock()
		if reserved {
			if len(p) != 0 || cap(p) != q.mtu || &p[:1][0] != &destination[0] {
				t.Fatal("head is not the reader's bounded slot")
			}
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("reader never reserved the head")
}

func TestFlowReservedFirstValidPacket(t *testing.T) {
	q := flowQueue(t)
	dst := bytes.Repeat([]byte{99}, q.mtu+17)
	done := make(chan error, 1)
	go func() {
		n, err := q.readTUN(dst[16:])
		if err == nil && n != q.mtu {
			err = io.ErrUnexpectedEOF
		}
		done <- err
	}()
	waitForTUNSlot(t, q, dst[16:])
	bad := flowPacket(64, 1)
	bad[3]++
	if n, err := q.tryPutBatch([][]byte{bad}); err != nil || n != 0 {
		t.Fatal("bad packet accepted")
	}
	waitForTUNSlot(t, q, dst[16:])
	p, next := flowPacket(q.mtu, 2), flowPacket(64, 3)
	if n, err := q.tryPutBatch([][]byte{bad, p, next}); err != nil || n != len(p)+len(next) {
		t.Fatal("wrong batch result")
	}
	clear(p)
	if err := waitFlow(t, done); err != nil || !bytes.Equal(dst[16:16+q.mtu], flowPacket(q.mtu, 2)) ||
		dst[15] != 99 || dst[16+q.mtu] != 99 || q.reserved || q.spares != 0 || q.count != 1 || q.packets[0] != nil {
		t.Fatal("first packet changed, crossed a boundary, or was retained")
	}
	clear(dst)
	if n, err := q.readTUN(dst[:63]); err != io.ErrShortBuffer || n != 0 || q.count != 1 {
		t.Fatal("short TUN buffer consumed the next packet")
	}
	if n, err := q.readTUN(dst); err != nil || n != len(next) || !bytes.Equal(dst[:n], next) {
		t.Fatal("next packet lost")
	}
}

func TestFlowReservedHeadCannotBeStolen(t *testing.T) {
	q := flowQueue(t)
	first, second := make([]byte, q.mtu), make([]byte, q.mtu)
	a, b := make(chan error, 1), make(chan error, 1)
	go func() { _, err := q.readTUN(first); a <- err }()
	waitForTUNSlot(t, q, first)
	go func() { _, err := q.read(second); b <- err }()
	// The entire ring can fill before the original reader runs again.
	q.mu.Lock()
	for i := 0; i < len(q.packets); i++ {
		q.appendLocked(flowPacket(64, byte(i+1)))
	}
	ok := q.count == len(q.packets) && &q.packets[q.head][0] == &first[0]
	q.mu.Unlock()
	if !ok || waitFlow(t, a) != nil || waitFlow(t, b) != nil || first[20] != 1 || second[20] != 2 {
		t.Fatal("reservation lost, overwritten, or did not count toward capacity")
	}
	for i := 3; i <= len(q.packets); i++ {
		if _, err := q.readTUN(second); err != nil || second[20] != byte(i) {
			t.Fatal("order changed at full capacity")
		}
	}
	for i := 0; i < len(q.packets)+1; i++ {
		if q.put(flowPacket(64, 88)) != nil {
			t.Fatal("write after wrap")
		}
		if _, err := q.readTUN(second); err != nil || first[20] != 1 {
			t.Fatal("returned storage was reused")
		}
	}
}

func TestFlowCloseRemovesTUNSlot(t *testing.T) {
	q := flowQueue(t)
	dst := make([]byte, q.mtu)
	done := make(chan error, 1)
	go func() { _, err := q.readTUN(dst); done <- err }()
	waitForTUNSlot(t, q, dst)
	q.close()
	if waitFlow(t, done) != io.EOF || q.reserved || q.count != 0 || q.packets[q.head] != nil {
		t.Fatal("closed queue retained a TUN slot")
	}
	if _, err := q.readTUN(dst); err != io.EOF || q.packets[q.head] != nil {
		t.Fatal("closed queue accepted a new reservation")
	}
}
