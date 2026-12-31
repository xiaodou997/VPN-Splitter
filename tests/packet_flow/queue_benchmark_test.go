// SPDX-License-Identifier: MIT
package main

import "testing"

// Run with the queue and its test fixtures. Keep the same number of pending
// packets between iterations. A depth of zero measures the cost of draining.
func BenchmarkPacketQueue(b *testing.B) {
	for _, size := range []struct {
		name string
		n    int
	}{{"64", 64}, {"512", 512}, {"1420", 1420}} {
		for _, load := range []struct {
			name         string
			width, depth int
		}{{"drain", 1, 0}, {"busy", 1, 1}, {"burst", 8, 8}} {
			b.Run(size.name+"/"+load.name, func(b *testing.B) {
				q, err := newPacketFlowQueue(1420)
				if err != nil {
					b.Fatal(err)
				}
				b.Cleanup(q.close)
				p, dst := flowPacket(size.n, 88), make([]byte, 1420)
				for i := 0; i < load.depth; i++ {
					if err := q.put(p); err != nil {
						b.Fatal(err)
					}
				}
				b.ReportAllocs()
				b.ResetTimer()
				for i := 0; i < b.N; i++ {
					for k := 0; k < load.width; k++ {
						if err := q.put(p); err != nil {
							b.Fatal(err)
						}
					}
					for k := 0; k < load.width; k++ {
						if n, err := q.read(dst); n != len(p) || err != nil {
							b.Fatal("unexpected packet")
						}
					}
				}
			})
		}
	}
}
