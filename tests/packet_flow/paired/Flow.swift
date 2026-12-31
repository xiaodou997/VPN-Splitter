// SPDX-License-Identifier: MIT
// An in-memory NetworkExtension module. One pending read, no system calls.
import Foundation

public final class NEPacketTunnelProvider {
    public let packetFlow = NEPacketTunnelFlow()
    public init() {}
}

public final class NEPacketTunnelFlow: @unchecked Sendable {
    public typealias Reader = @Sendable ([Data], [NSNumber]) -> Void
    private let lock = NSCondition()
    private var reader: Reader?
    private var requested: UInt64 = 0, echoed: UInt64 = 0
    private var expected = [Data]()
    private var returned = 0, issued = 0, width = 0

    public func readPackets(completionHandler: @escaping Reader) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock(); defer { lock.unlock() }
        precondition(reader == nil)
        reader = completionHandler
        requested = now
        lock.signal()
    }

    public func writePackets(_ packets: [Data], withProtocols protocols: [NSNumber]) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock(); defer { lock.unlock() }
        precondition(packets.count == protocols.count)
        for i in packets.indices {
            precondition(protocols[i].int32Value == AF_INET && returned < issued &&
                         expected[returned % expected.count] == packets[i], "bad or reordered packet")
            returned += 1
        }
        echoed = now
        if reader != nil && (issued == returned || issued - returned + width <= expected.count) { lock.signal() }
        return true
    }

    /// Only the test driver waits here. One batch for latency, or a stream
    /// with up to one pattern (32 packets) waiting for their echoes.
    public func measure(_ groups: [[Data]], _ protocols: [NSNumber], _ reply: [Data], total: Int) -> (Int, Int, Int, UInt64) {
        let deadline = Date().addingTimeInterval(10)
        lock.lock(); defer { lock.unlock() }
        while reader == nil { precondition(lock.wait(until: deadline)) }
        expected = reply
        width = protocols.count
        issued = 0
        returned = 0
        let start = DispatchTime.now().uptimeNanoseconds
        while issued < total {
            while reader == nil || issued - returned + width > expected.count {
                precondition(lock.wait(until: deadline), "timeout waiting for reader or echo")
            }
            let receive = reader!
            reader = nil
            let batch = groups[(issued / width) % groups.count]
            issued += width
            lock.unlock()
            receive(batch, protocols)
            lock.lock()
        }
        while reader == nil || returned != total { precondition(lock.wait(until: deadline), "incomplete") }
        return (Int(requested - start), Int(echoed - start), Int(DispatchTime.now().uptimeNanoseconds - start), start)
    }
}
