// SPDX-License-Identifier: MIT
// Only compiled after the normal socket regression suite.
package conn

import (
	"bytes"
	"testing"
	"time"
)

func TestSocketTimingLoopback(t *testing.T) {
	pair, targets := TestLoopbackBinds()
	StartSocketTiming(pair, false)
	for _, b := range pair {
		if _, _, err := b.Open(0); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { b.Close() })
	}
	for i, tx := range pair {
		addr, err := tx.ParseEndpoint(targets[i].String())
		if err != nil {
			t.Fatal(err)
		}
		rx := &sockets[1-i]
		if err := rx.conn.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
			t.Fatal(err)
		}
		dst := make([]byte, wireSize)
		packet := bytes.Repeat([]byte{byte(i + 1)}, wireSize)
		batch := sockets[i].sent.Load() / width
		for j := 0; j < width; j++ {
			packet[0] = byte(j)
			if err := tx.Send([][]byte{packet}, addr); err != nil {
				t.Fatal(err)
			}
			n, source, err := observedRead(rx.conn, dst)
			if err != nil || n != wireSize || source != targets[1-i] || !bytes.Equal(dst, packet) {
				t.Fatal("instrumented datagram changed")
			}
		}
		from, to := sockets[i].txStart[batch], sockets[i].txEnd[batch]
		at, end := rx.arrival[batch], rx.rxEnd[batch]
		if from == 0 || from > at || at > end || from > to || to > rx.rxStart[batch] || rx.worst[batch] < end-at {
			t.Fatal("invalid socket timing")
		}
	}
}

func TestSocketTimingRejectsMissingTimestamp(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("accepted missing timestamp")
		}
	}()
	arrivalTime(nil)
}
