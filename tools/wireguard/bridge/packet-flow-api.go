// SPDX-License-Identifier: MIT
package main

// #include <stdint.h>
// #include <sys/uio.h>
import "C"

import (
	"io"
	"strconv"
	"strings"
	"sync"
	"unsafe"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
)

// Registry locks never span blocking packet I/O or engine shutdown. Handles come
// from the existing monotonic lifecycle registry; stopped handles are not reused.
var packetFlows = struct {
	sync.Mutex
	items    map[int32]*packetFlowTUN
	starting bool
	stopping bool
}{items: make(map[int32]*packetFlowTUN)}

func findPacketFlow(handle int32) *packetFlowTUN {
	packetFlows.Lock()
	defer packetFlows.Unlock()
	return packetFlows.items[handle]
}

//export wgTurnOnPacketFlow
func wgTurnOnPacketFlow(settings *C.char, mtu int32) int32 {
	config, ok := bridgeSettings(settings)
	if !ok {
		return -1
	}
	packetFlows.Lock()
	if packetFlows.starting || packetFlows.stopping || len(packetFlows.items) != 0 {
		packetFlows.Unlock()
		return -1
	}
	packetFlows.starting = true
	packetFlows.Unlock()
	defer func() {
		packetFlows.Lock()
		packetFlows.starting = false
		packetFlows.Unlock()
	}()
	flow, err := newPacketFlowTUN(int(mtu))
	if err != nil {
		return -1
	}
	handle := engines.start(config, func() (bridgeDevice, error) {
		flow.restoreScheduler = configurePacketFlowScheduler(config)
		logger := &device.Logger{Verbosef: device.DiscardLogf, Errorf: device.DiscardLogf}
		return device.NewDevice(flow, conn.NewStdNetBind(), logger), nil
	})
	if handle < 0 {
		flow.Close()
		return -1
	}
	packetFlows.Lock()
	packetFlows.items[handle] = flow
	packetFlows.Unlock()
	requestHandshakes(handle)
	return handle
}

// The engine starts a handshake only for traffic or a keepalive. Asking for one at
// once tells the user whether the server answers. Turning the keepalive on sends one
// packet; peers that had none go back to none in the same step.
func requestHandshakes(handle int32) {
	if settings, ok := engines.get(handle); ok {
		on, off := handshakeRequest(settings)
		if on != "" {
			engines.set(handle, on)
			engines.set(handle, off)
		}
	}
}

func handshakeRequest(settings string) (on, off string) {
	var key string
	for len(settings) > 0 {
		var line string
		line, settings, _ = strings.Cut(settings, "\n")
		if value, found := strings.CutPrefix(line, "public_key="); found {
			key = value
		} else if line == "persistent_keepalive_interval=0" && key != "" {
			peer := "public_key=" + key + "\nupdate_only=true\npersistent_keepalive_interval="
			on += peer + "25\n"
			off += peer + "0\n"
			key = ""
		}
	}
	return on, off
}

//export wgRefreshPacketFlow
func wgRefreshPacketFlow(handle int32, endpoints *C.char) int32 {
	config, ok := bridgeSettings(endpoints)
	if !ok || findPacketFlow(handle) == nil || engines.set(handle, config) != 0 {
		return -1
	}
	engines.bump(handle)
	requestHandshakes(handle)
	return 0
}

// Pair ONLY with wgTurnOnPacketFlow. Closing queues first interrupts C/Swift and
// WireGuard workers before engines.stop waits for the engine's lifecycle lock.
//
//export wgTurnOffPacketFlow
func wgTurnOffPacketFlow(handle int32) {
	packetFlows.Lock()
	flow := packetFlows.items[handle]
	delete(packetFlows.items, handle)
	if flow != nil {
		packetFlows.stopping = true
	}
	packetFlows.Unlock()
	if flow != nil {
		flow.Close()
		engines.stop(handle)
		packetFlows.Lock()
		packetFlows.stopping = false
		packetFlows.Unlock()
	}
}

// Buffers must be valid, caller-owned memory throughout the call. No pointer is
// retained. A length check cannot prove arbitrary native pointers are safe.
//
//export wgReadPacketFlow
func wgReadPacketFlow(handle int32, buffer *C.uint8_t, capacity int32) int32 {
	flow := findPacketFlow(handle)
	if flow == nil || buffer == nil || capacity < int32(flow.mtu) || capacity > 65535 {
		return -1
	}
	n, err := flow.output.read(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(capacity)))
	if err != nil {
		return -1
	}
	return int32(n)
}

// Returns the number of lengths written. Their sum fits in the caller's
// single packet buffer. Neither the bytes nor the length table escape.
//
//export wgReadPacketFlowBatch
func wgReadPacketFlowBatch(handle int32, buffer *C.uint8_t, capacity int32, sizes *C.uint16_t, limit int32) int32 {
	flow := findPacketFlow(handle)
	if flow == nil || buffer == nil || capacity != int32(flow.mtu) || sizes == nil || limit < 1 || limit > packetFlowBatchLimit {
		return -1
	}
	n, err := flow.output.readBatch(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(capacity)),
		unsafe.Slice((*uint16)(unsafe.Pointer(sizes)), int(limit)))
	if err != nil {
		return -1
	}
	return int32(n)
}

//export wgWritePacketFlow
func wgWritePacketFlow(handle int32, buffer *C.uint8_t, length int32) int32 {
	flow := findPacketFlow(handle)
	if flow == nil || buffer == nil || length < 20 || length > int32(flow.mtu) {
		return -1
	}
	switch flow.input.put(unsafe.Slice((*byte)(unsafe.Pointer(buffer)), int(length))) {
	case nil:
		return length
	case errPacketFlowInput:
		return 0 // not one whole IP packet: dropped, the flow stays usable
	default:
		return -1
	}
}

// The vector and its contents are borrowed through this call only.
// Check all native extents before permitting the first queue mutation.
//
//export wgTryWritePacketFlowBatch
func wgTryWritePacketFlowBatch(handle int32, vector *C.struct_iovec, count int32) int32 {
	flow := findPacketFlow(handle)
	if flow == nil || vector == nil || count < 1 || count > packetFlowBatchLimit {
		return -1
	}
	var packets [packetFlowBatchLimit][]byte
	for i, view := range unsafe.Slice(vector, int(count)) {
		if view.iov_base == nil || view.iov_len < 20 || uint64(view.iov_len) > uint64(flow.mtu) {
			return -1
		}
		packets[i] = unsafe.Slice((*byte)(view.iov_base), int(view.iov_len))
	}
	n, err := flow.input.tryPutBatch(packets[:count])
	switch err {
	case nil:
		return int32(n)
	case io.ErrShortWrite:
		return -2
	default:
		return -1
	}
}

// Only the observation bit crosses the ABI. The internal configuration may
// contain sensitive values and must never be returned to Swift or logged.
func anyPeerHandshake(settings string) bool {
	const key = "last_handshake_time_sec="
	for len(settings) > 0 {
		var line string
		line, settings, _ = strings.Cut(settings, "\n")
		if raw, found := strings.CutPrefix(line, key); found {
			value, err := strconv.ParseUint(raw, 10, 63)
			if err == nil && value > 0 {
				return true
			}
		}
	}
	return false
}

//export wgPacketFlowHandshake
func wgPacketFlowHandshake(handle int32) int32 {
	if findPacketFlow(handle) != nil {
		if settings, ok := engines.get(handle); ok && anyPeerHandshake(settings) {
			return 1
		}
	}
	return 0
}
