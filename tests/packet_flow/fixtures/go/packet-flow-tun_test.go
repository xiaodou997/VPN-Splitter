// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"encoding/binary"
	"io"
	"testing"

	"golang.zx2c4.com/wireguard/tun"
)

func TestFlowTUNUsesNoDescriptor(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	if f.File() != nil || f.BatchSize() != 1 {
		t.Fatal("unexpected native resource")
	}
	if m, e := f.MTU(); e != nil || m != 1420 {
		t.Fatal("bad MTU")
	}
	if n, e := f.Name(); e != nil || n != "vpnsplitter-packet-flow" {
		t.Fatal("OS interface claimed")
	}
	if e := <-f.Events(); e != tun.EventUp {
		t.Fatal("missing up event")
	}
	f.Close()
	if _, ok := <-f.Events(); ok {
		t.Fatal("event stream not closed")
	}
}
func TestFlowTUNReadUsesOffsetAndSizes(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	p := flowPacket(64, 11)
	_ = f.input.put(p)
	buf := bytes.Repeat([]byte{99}, 160)
	sizes := []int{999}
	n, err := f.Read([][]byte{buf}, sizes, 16)
	if err != nil || n != 1 || sizes[0] != 64 || !bytes.Equal(buf[16:80], p) || buf[15] != 99 || buf[80] != 99 {
		t.Fatal("read changed framing")
	}
}
func TestFlowTUNWriteUsesOffset(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	p := flowPacket(64, 11)
	n, err := f.Write([][]byte{append(make([]byte, 16), p...)}, 16)
	if err != nil || n != 1 {
		t.Fatal("write rejected")
	}
	out := make([]byte, 64)
	_, err = f.output.read(out)
	if err != nil || !bytes.Equal(out, p) {
		t.Fatal("write changed framing")
	}
}
func TestFlowTUNFollowsTheEnginesBatches(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	_ = f.input.put(flowPacket(64, 11))
	bufs := make([][]byte, 128)
	for i := range bufs {
		bufs[i] = make([]byte, 1500)
	}
	if n, err := f.Read(bufs, make([]int, 128), 16); err != nil || n != 1 {
		t.Fatal("a larger batch ended the reader")
	}
	n, err := f.Write([][]byte{flowPacket(64, 1), make([]byte, 64), flowPacket(64, 2)}, 0)
	if n != 2 || err != errPacketFlowInput || f.output.count != 2 {
		t.Fatal("one bad packet took others with it")
	}
}
func TestHandshakeRequestTurnsKeepaliveOnAndBackOff(t *testing.T) {
	on, off := handshakeRequest("private_key=s\npublic_key=a\nendpoint=x\npersistent_keepalive_interval=0\npublic_key=b\npersistent_keepalive_interval=25\n")
	if on != "public_key=a\nupdate_only=true\npersistent_keepalive_interval=25\n" ||
		off != "public_key=a\nupdate_only=true\npersistent_keepalive_interval=0\n" {
		t.Fatal("wrong request")
	}
	if on, off = handshakeRequest("persistent_keepalive_interval=0\n"); on != "" || off != "" {
		t.Fatal("request without a peer")
	}
}
func TestFlowTUNRejectsInvalidBuffers(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	for _, o := range []int{-1, 100} {
		if _, e := f.Read([][]byte{make([]byte, 64)}, []int{0}, o); e == nil {
			t.Fatal("bad read offset")
		}
		if _, e := f.Write([][]byte{make([]byte, 64)}, o); e == nil {
			t.Fatal("bad write offset")
		}
	}
	if _, e := f.Read(nil, nil, 0); e == nil {
		t.Fatal("missing buffers")
	}
	if _, e := f.Read([][]byte{make([]byte, 64)}, nil, 0); e == nil {
		t.Fatal("missing sizes")
	}
	if _, e := f.Write(nil, 0); e == nil {
		t.Fatal("missing packet")
	}
}
func TestFlowTUNCloseReleasesBothDirections(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	read := make(chan error, 1)
	write := make(chan error, 1)
	for i := 0; i < packetFlowQueueCapacity; i++ {
		_ = f.output.put(flowPacket(64, 0))
	}
	go func() { _, e := f.Read([][]byte{make([]byte, 1420)}, []int{0}, 0); read <- e }()
	go func() { _, e := f.Write([][]byte{flowPacket(64, 1)}, 0); write <- e }()
	f.Close()
	f.Close()
	if waitFlow(t, read) != io.EOF || waitFlow(t, write) != io.ErrClosedPipe {
		t.Fatal("close did not release I/O")
	}
}
func TestFlowTUNNoPartialWriteOnBadPacket(t *testing.T) {
	f, _ := newPacketFlowTUN(1420)
	defer f.Close()
	if n, e := f.Write([][]byte{make([]byte, 64)}, 0); n != 0 || e == nil {
		t.Fatal("bad packet written")
	}
	if f.output.count != 0 {
		t.Fatal("bad output queued")
	}
}

func TestAnyPeerHandshake(t *testing.T) {
	const field = "last_handshake_time_sec="
	for _, input := range []string{"", "not_" + field + "7", field + "0", field + "-3", field + "bad"} {
		if anyPeerHandshake(input) {
			t.Fatal("invalid handshake")
		}
	}
	for _, input := range []string{"other=synthetic\n" + field + "123\nrx_bytes=456\n", field + "0\npublic_key=x\n" + field + "8"} {
		if !anyPeerHandshake(input) {
			t.Fatal("missing observed handshake")
		}
	}
}

// Reuse both ends immediately. A slot retained after Read or a partial
// commit before falling back to individual writes would corrupt the sequence.
func TestFlowTUNSequenceUnderContention(t *testing.T) {
	f, err := newPacketFlowTUN(1420)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	const batches = 8192
	lengths := [...]int{64, 1420, 512, 1420, 64, 40, 1420, 128}
	var packets [len(lengths)][]byte
	for i := range packets {
		packets[i] = flowPacket(lengths[i], byte(i))
	}
	done := make(chan error, 1)
	go func() {
		for j := 0; j < batches; j++ {
			for i, p := range packets {
				binary.BigEndian.PutUint32(p[20:24], uint32(len(packets)*j+i))
			}
			_, e := f.input.tryPutBatch(packets[:])
			if e == io.ErrShortWrite {
				for _, p := range packets {
					if e = f.input.put(p); e != nil {
						break
					}
				}
			}
			if e != nil {
				done <- e
				return
			}
		}
		done <- nil
	}()
	dst := bytes.Repeat([]byte{255}, 1436)
	sizes := make([]int, 1)
	for i := 0; i < batches*len(packets); i++ {
		n, err := f.Read([][]byte{dst}, sizes, 16)
		if n != 1 || err != nil || sizes[0] != lengths[i%len(lengths)] || dst[15] != 255 ||
			binary.BigEndian.Uint32(dst[36:40]) != uint32(i) || dst[40] != byte(i%len(lengths)) {
			t.Fatalf("invalid sequence at %d", i)
		}
		clear(dst[16:])
	}
	if e := <-done; e != nil {
		t.Fatal(e)
	}
}
