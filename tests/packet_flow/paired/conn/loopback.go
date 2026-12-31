// SPDX-License-Identifier: MIT
// Test fixture only. Both endpoints are opened before the tunnel starts.
// All datagrams use the pinned StdNetBind send and receive implementations.
package conn

import (
	"context"
	"net"
	"net/netip"
	"os"
)

type testLoopback struct {
	*StdNetBind
	listener *net.UDPConn
}

func TestLoopbackBinds() ([2]Bind, [2]netip.AddrPort) {
	var binds [2]Bind
	var targets [2]netip.AddrPort
	for i := range binds {
		network, address := "udp4", "127.0.0.1:0"
		if os.Getenv("PAIR_NETWORK") == "udp6" {
			network, address = "udp6", "[::1]:0"
		}
		c, err := listenConfig().ListenPacket(context.Background(), network, address)
		if err != nil {
			panic("loopback unavailable")
		}
		udp := c.(*net.UDPConn)
		binds[i] = &testLoopback{NewStdNetBind().(*StdNetBind), udp}
		targets[1-i] = udp.LocalAddr().(*net.UDPAddr).AddrPort()
	}
	return binds, targets
}

func (s *testLoopback) Open(_ uint16) ([]ReceiveFunc, uint16, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.listener == nil {
		return nil, 0, ErrBindAlreadyOpen
	}
	c := s.listener
	s.listener = nil
	here := c.LocalAddr().(*net.UDPAddr).AddrPort()
	if !here.Addr().IsLoopback() {
		panic("expected loopback")
	}
	if here.Addr().Is4() {
		s.ipv4 = c
		return []ReceiveFunc{s.makeReceiveIPv4(nil, c, false)}, here.Port(), nil
	}
	s.ipv6 = c
	return []ReceiveFunc{s.makeReceiveIPv6(nil, c, false)}, here.Port(), nil
}
