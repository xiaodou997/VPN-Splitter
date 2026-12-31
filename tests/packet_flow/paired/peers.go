// SPDX-License-Identifier: MIT
// Test process only. Two pinned devices exchange datagrams through the
// upstream in-memory Bind. No socket, interface, profile or stored key.
package main

// #include <stdint.h>
import "C"

import (
	"crypto/ecdh"
	"crypto/rand"
	"fmt"

	"golang.zx2c4.com/wireguard/conn/bindtest"
	"golang.zx2c4.com/wireguard/device"
)

var flows [2]*packetFlowTUN
var peers [2]*device.Device

//export benchStart
func benchStart(_ *C.char, mtu int32) int32 {
	binds := bindtest.NewChannelBinds()
	var keys [2]*ecdh.PrivateKey
	for i := range keys {
		k, err := ecdh.X25519().GenerateKey(rand.Reader)
		if err != nil {
			panic("fixture init")
		}
		keys[i] = k
	}
	for i := range keys {
		f, err := newPacketFlowTUN(int(mtu))
		if err != nil {
			panic("fixture MTU")
		}
		flows[i] = f
		logger := &device.Logger{Verbosef: device.DiscardLogf, Errorf: device.DiscardLogf}
		peers[i] = device.NewDevice(f, binds[i], logger)
		settings := fmt.Sprintf("private_key=%x\npublic_key=%x\nendpoint=127.0.0.1:%d\nallowed_ip=10.0.0.%d/32\n", keys[i].Bytes(), keys[1-i].PublicKey().Bytes(), 1+i, 2-i)
		if peers[i].IpcSet(settings) != nil || peers[i].Up() != nil {
			panic("fixture up")
		}
	}
	packetFlows.Lock()
	packetFlows.items[123] = flows[0]
	packetFlows.Unlock()
	go echo(flows[1], int(mtu))
	return 123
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
	packetFlows.Lock()
	delete(packetFlows.items, handle)
	packetFlows.Unlock()
	for _, f := range flows {
		f.Close()
	}
	for _, d := range peers {
		d.Close()
	}
}
