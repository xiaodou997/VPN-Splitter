// SPDX-License-Identifier: MIT
// TEST DOUBLE: in-memory flow, no TUN/NE/system settings.
import Foundation
public final class NEPacketTunnelFlow: @unchecked Sendable {
    public typealias Reader = @Sendable ([Data], [NSNumber]) -> Void
    private let lock = NSLock()
    private var reader: Reader?
    private var prior: Reader?
    private var written: [Data] = []
    private var rejectWrites = false
    private var refused = 0
    private var immediate: [Data] = []
    public init() {}
    public func preload(_ packets: [Data]) {
        lock.lock(); immediate = packets.reversed(); lock.unlock()
    }
    public func readPackets(completionHandler: @escaping Reader) {
        lock.lock(); precondition(reader == nil)
        if let packet = immediate.popLast() {
            lock.unlock()
            completionHandler([packet], [NSNumber(value: 2)])
        } else {
            reader = completionHandler
            lock.unlock()
        }
    }
    public func writePackets(_ packets: [Data], withProtocols protocols: [NSNumber]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !rejectWrites else { refused += packets.count; return false }
        precondition(zip(packets, protocols).allSatisfy { $1.int32Value == ($0[0] >> 4 == 6 ? 30 : 2) })
        written += packets; return true
    }
    public var readIsPending: Bool { lock.lock(); defer { lock.unlock() }; return reader != nil }
    public var packets: [Data] { lock.lock(); defer { lock.unlock() }; return written }
    public var refusedCount: Int { lock.lock(); defer { lock.unlock() }; return refused }
    public func failWrites(_ value: Bool) { lock.lock(); rejectWrites = value; lock.unlock() }
    public func inject(_ packets: [Data], family: Int32 = 2, duplicate: Bool = false) {
        lock.lock(); let callback = reader; reader = nil; prior = callback; lock.unlock()
        precondition(callback != nil)
        let protocols = packets.map { _ in NSNumber(value: family) }
        callback?(packets, protocols)
        if duplicate { callback?(packets, protocols) }
    }
    public func replayOld(_ packet: Data) {
        lock.lock(); let callback = prior ?? reader; lock.unlock()
        callback?([packet], [NSNumber(value: 2)])
    }
}
public final class NEPacketTunnelProvider {
    public let packetFlow = NEPacketTunnelFlow()
    public init() {}
}
