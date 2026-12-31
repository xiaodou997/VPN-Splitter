// SPDX-License-Identifier: MIT
#ifndef VPN_SPLITTER_PACKET_FLOW_H
#define VPN_SPLITTER_PACKET_FLOW_H
#include <stdint.h>
// Borrowed buffers remain valid for the complete (potentially blocking) call.
// The bridge copies input and never retains a caller-owned pointer.
int32_t wgTurnOnPacketFlow(const char *settings, int32_t mtu);
int32_t wgPacketFlowHandshake(int32_t handle);
// New peer endpoints, new sockets and new handshakes after a change of network.
int32_t wgRefreshPacketFlow(int32_t handle, const char *endpoints);
void wgTurnOffPacketFlow(int32_t handle);
int32_t wgReadPacketFlow(int32_t handle, uint8_t *buffer, int32_t capacity);
// Read 1..limit whole packets into one MTU. Returns their count, or -1.
// sizes has limit entries (1..8). Waits only for the first packet.
int32_t wgReadPacketFlowBatch(int32_t handle, uint8_t *buffer, int32_t capacity, uint16_t *sizes, int32_t limit);
int32_t wgWritePacketFlow(int32_t handle, const uint8_t *buffer, int32_t length);
#endif
