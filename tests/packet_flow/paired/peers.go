// SPDX-License-Identifier: MIT
// Test process only. The client runs the real lifecycle with a fixture Bind.
// The second peer echoes through an in-memory TUN. Neither peer uses a file.
package main

// #include <stdint.h>
// #include <stdlib.h>
import "C"

import (
	"crypto/ecdh"
	"crypto/rand"
	"fmt"
	"os"
	"runtime"
	"unsafe"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/conn/bindtest"
	"golang.zx2c4.com/wireguard/device"
)

var clientBind conn.Bind
var server *device.Device
var remote *packetFlowTUN
var originalLimit int

//export benchStart
func benchStart(_ *C.char, mtu int32) int32 {
	originalLimit = runtime.GOMAXPROCS(0)
	var binds [2]conn.Bind
	endpoints := [2]string{"127.0.0.1:1", "127.0.0.1:2"}
	switch os.Getenv("PAIR_NETWORK") {
	case "memory":
		binds = bindtest.NewChannelBinds()
	case "udp4", "udp6":
		pair, addresses := conn.TestLoopbackBinds()
		binds = pair
		for i := range addresses {
			endpoints[i] = addresses[i].String()
		}
	default:
		panic("missing test transport")
	}
	var keys [2]*ecdh.PrivateKey
	for i := range keys {
		k, err := ecdh.X25519().GenerateKey(rand.Reader)
		if err != nil {
			panic("fixture init")
		}
		keys[i] = k
	}
	settings := func(i int) string {
		return fmt.Sprintf("private_key=%x\npublic_key=%x\nendpoint=%s\nallowed_ip=10.0.0.%d/32\n", keys[i].Bytes(), keys[1-i].PublicKey().Bytes(), endpoints[i], 2-i)
	}
	f, err := newPacketFlowTUN(int(mtu))
	if err != nil {
		panic("fixture MTU")
	}
	remote = f
	server = device.NewDevice(f, binds[1], &device.Logger{Verbosef: device.DiscardLogf, Errorf: device.DiscardLogf})
	if server.IpcSet(settings(1)) != nil || server.Up() != nil {
		panic("fixture up")
	}
	go echo(f, int(mtu))
	clientBind = binds[0]
	cfg := C.CString(settings(0))
	defer C.free(unsafe.Pointer(cfg))
	return wgTurnOnPacketFlow(cfg, mtu)
}

// Only the two fixture addresses differ in the last octet.
func echo(f *packetFlowTUN, mtu int) {
	buf := make([]byte, mtu)
	for {
		n, err := f.output.read(buf)
		if err != nil {
			return
		}
		buf[15], buf[19] = buf[19], buf[15]
		if f.input.put(buf[:n]) != nil {
			return
		}
	}
}

//export benchStop
func benchStop(handle int32) {
	wgTurnOffPacketFlow(handle)
	remote.Close()
	server.Close()
	if runtime.GOMAXPROCS(0) != originalLimit {
		panic("scheduler not restored")
	}
	// One process per run. Collect Go totals only after both peers stop.
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	fmt.Fprintf(os.Stderr, "go_heap %d %d %d\n", stats.TotalAlloc, stats.Mallocs, stats.NumGC)
}
