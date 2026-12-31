// SPDX-License-Identifier: MIT
// Only run with explicit loopback UDP. Never open an upstream wildcard listener.
package conn

import (
	"bytes"
	"errors"
	"net"
	"os"
	"syscall"
	"testing"
	"time"
)

func TestSplitterLoopbackDatagrams(t *testing.T) {
	binds, targets := TestLoopbackBinds()
	for _, bind := range binds {
		if bind.BatchSize() != 1 {
			t.Fatal("expected a single Darwin datagram")
		}
		if _, _, err := bind.Open(0); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { bind.Close() })
	}
	sender := binds[0].(*testLoopback)
	receiver := binds[1].(*testLoopback)
	socket := receiver.ipv4
	read := receiver.makeReceiveIPv4(nil, socket, false)
	if targets[0].Addr().Is6() {
		socket = receiver.ipv6
		read = receiver.makeReceiveIPv6(nil, socket, false)
	}
	endpoint, err := sender.ParseEndpoint(targets[0].String())
	if err != nil {
		t.Fatal(err)
	}
	if err := socket.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	bufs := [][]byte{make([]byte, 65535)}
	sizes, endpoints := make([]int, 1), make([]Endpoint, 1)
	for _, length := range []int{0, 1, 64, 1452, 8192, 65507, 0, 1420} {
		packet := bytes.Repeat([]byte{byte(length)}, length)
		if err := sender.Send([][]byte{packet}, endpoint); err != nil {
			t.Fatal(err)
		}
		n, err := read(bufs, sizes, endpoints)
		if err != nil || n != 1 || sizes[0] != length || !bytes.Equal(packet, bufs[0][:length]) {
			t.Fatalf("datagram %d mismatch: %v", length, err)
		}
		if length > 0 && endpoints[0].DstToString() != targets[1].String() {
			t.Fatal("wrong sender")
		}
	}

	sender.blackhole4, sender.blackhole6 = true, true
	if err := sender.Send([][]byte{{1}}, endpoint); err != nil {
		t.Fatal(err)
	}
	if err := socket.SetReadDeadline(time.Now().Add(20 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if n, err := read(bufs, sizes, endpoints); n != 0 || !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal("unexpected delivery or timeout result")
	}
	sender.blackhole4, sender.blackhole6 = false, false
	receiver.Close()
	if n, err := read(bufs, sizes, endpoints); n != 0 || !errors.Is(err, net.ErrClosed) {
		t.Fatal("closed receiver")
	}
	sender.Close()
	if err := sender.Send([][]byte{{1}}, endpoint); !errors.Is(err, syscall.EAFNOSUPPORT) {
		t.Fatal("closed sender")
	}
}

func BenchmarkSplitterDatagram(b *testing.B) {
	binds, targets := TestLoopbackBinds()
	for _, bind := range binds {
		if _, _, err := bind.Open(0); err != nil {
			b.Fatal(err)
		}
		b.Cleanup(func() { bind.Close() })
	}
	ep, err := binds[0].ParseEndpoint(targets[0].String())
	if err != nil {
		b.Fatal(err)
	}
	receiver := binds[1].(*testLoopback)
	socket := receiver.ipv4
	if targets[0].Addr().Is6() {
		socket = receiver.ipv6
	}
	if err := socket.SetReadDeadline(time.Now().Add(15 * time.Second)); err != nil {
		b.Fatal(err)
	}
	out, in := [][]byte{make([]byte, 1452)}, [][]byte{make([]byte, 65535)}
	sizes, endpoints := make([]int, 1), make([]Endpoint, 1)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		out[0][0] = byte(i)
		if err := binds[0].Send(out, ep); err != nil {
			b.Fatal(err)
		}
		n, err := receiver.receiveIP(nil, socket, false, in, sizes, endpoints)
		if err != nil || n != 1 || sizes[0] != len(out[0]) || !bytes.Equal(out[0], in[0][:sizes[0]]) {
			b.Fatal("datagram mismatch")
		}
	}
}
