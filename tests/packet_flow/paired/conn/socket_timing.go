// SPDX-License-Identifier: MIT
// Compiled only into the optional macOS loopback measurement process.
package conn

/*
#include <mach/mach_time.h>
#include <time.h>
static uint64_t ticksToNS(uint64_t ticks) {
    mach_timebase_info_data_t scale;
    if (mach_timebase_info(&scale) != KERN_SUCCESS || !scale.denom) return 0;
    return (uint64_t)((__uint128_t)ticks * scale.numer / scale.denom);
}
*/
import "C"

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"net"
	"net/netip"
	"os"
	"runtime/trace"
	"sync/atomic"
	"syscall"
)

const (
	warmup   = 32
	batches  = warmup + 16_384
	width    = 8
	wireSize = 1452 // Synthetic inner IPv4 MTU plus the transport framing.
)

// Each fixture socket has exactly one reader. The receiver records kernel
// arrival times, even for packets which arrived before ReadMsg was called.
type socketSamples struct {
	conn                                           *net.UDPConn
	received, sent                                 atomic.Uint32
	txStart, txEnd, arrival, rxStart, rxEnd, worst [batches]uint64
}

var sockets [2]socketSamples
var schedulerFile *os.File

func socketClock() uint64 { return uint64(C.clock_gettime_nsec_np(C.CLOCK_UPTIME_RAW)) }

func StartSocketTiming(pair [2]Bind, scheduler bool) {
	for i, b := range pair {
		c := b.(*testLoopback).listener
		if !c.LocalAddr().(*net.UDPAddr).IP.IsLoopback() {
			panic("expected loopback socket")
		}
		raw, err := c.SyscallConn()
		if err != nil {
			panic("missing socket control")
		}
		var optionErr error
		err = raw.Control(func(fd uintptr) {
			optionErr = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_TIMESTAMP_MONOTONIC, 1)
		})
		if err != nil || optionErr != nil {
			panic("missing receive timestamp option")
		}
		sockets[i].conn = c
	}
	if scheduler {
		f, err := os.OpenFile("scheduler.trace", os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil || trace.Start(f) != nil {
			panic("cannot start Go execution trace")
		}
		schedulerFile = f
	}
}

func socketIndex(c *net.UDPConn) int {
	for i := range sockets {
		if c == sockets[i].conn {
			return i
		}
	}
	panic("unexpected socket")
}

// Called once by the test TUN after its first successful input read.
func MarkInputReader() {
	trace.Log(context.Background(), "splitter.io", "input")
}

// Only the capture fixture calls this. A full-MTU echo occupies one whole
// read buffer. The synchronous Swift loop returns to Go on the same thread.
var outputPackets atomic.Uint32

func MarkOutputRead() {
	if outputPackets.Add(1)%width == 0 {
		trace.Log(context.Background(), "splitter.io", "output")
	}
}

func observedSend(c *net.UDPConn, p []byte, addr netip.AddrPort) error {
	if len(p) != wireSize {
		_, _, err := c.WriteMsgUDPAddrPort(p, nil, addr)
		return err
	}
	m := &sockets[socketIndex(c)]
	n := m.sent.Add(1)
	if schedulerFile != nil && n == 1 {
		trace.Log(context.Background(), "splitter.io", []string{"send_out", "send_back"}[socketIndex(c)])
	}
	if n%width == 0 {
		m.txStart[n/width-1] = socketClock()
	}
	_, _, err := c.WriteMsgUDPAddrPort(p, nil, addr)
	if n%width == 0 {
		m.txEnd[n/width-1] = socketClock()
	}
	return err
}

func arrivalTime(control []byte) uint64 {
	msgs, err := syscall.ParseSocketControlMessage(control)
	if err == nil {
		for _, msg := range msgs {
			if msg.Header.Level == syscall.SOL_SOCKET && msg.Header.Type == syscall.SCM_TIMESTAMP_MONOTONIC && len(msg.Data) == 8 {
				return uint64(C.ticksToNS(C.uint64_t(binary.NativeEndian.Uint64(msg.Data))))
			}
		}
	}
	panic("missing monotonic datagram timestamp")
}

func observedRead(c *net.UDPConn, p []byte) (int, netip.AddrPort, error) {
	var control [64]byte
	begin := socketClock()
	n, k, flags, addr, err := c.ReadMsgUDPAddrPort(p, control[:])
	end := socketClock()
	if err != nil || n != wireSize {
		return n, addr, err
	}
	if flags&syscall.MSG_CTRUNC != 0 {
		panic("truncated receive control")
	}
	at := arrivalTime(control[:k])
	if at == 0 || at > end {
		panic("invalid receive clock")
	}
	i := socketIndex(c)
	m := &sockets[i]
	count := m.received.Add(1)
	batch := (count - 1) / width
	m.worst[batch] = max(m.worst[batch], end-at)
	if count%width == 0 {
		m.arrival[batch], m.rxStart[batch], m.rxEnd[batch] = at, begin, end
	}
	// Identify the actual receiver, never the goroutine that later wakes it.
	if schedulerFile != nil && count == 1 {
		trace.Log(context.Background(), "splitter.io", []string{"back", "out"}[i])
	}
	return n, addr, nil
}

func ReportSocketTiming() {
	// Called after both devices close, outside the timed workload.
	if schedulerFile != nil {
		trace.Log(context.Background(), "splitter.io", "stop")
		trace.Stop()
		if schedulerFile.Close() != nil {
			panic("cannot finish Go execution trace")
		}
	}
	out := json.NewEncoder(os.Stderr)
	for i := range sockets {
		tx, rx := &sockets[i], &sockets[1-i]
		if tx.sent.Load() != batches*width || rx.received.Load() != batches*width {
			panic("socket sample count mismatch")
		}
		for _, series := range []*[batches]uint64{&tx.txStart, &tx.txEnd, &rx.arrival, &rx.rxStart, &rx.rxEnd, &rx.worst} {
			if out.Encode(series[warmup:]) != nil {
				panic("cannot write socket timings")
			}
		}
	}
}
