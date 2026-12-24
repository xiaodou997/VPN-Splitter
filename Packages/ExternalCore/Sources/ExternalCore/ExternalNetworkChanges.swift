// SPDX-License-Identifier: MIT
import Foundation

/// Reads only the kind of a routing message. No address is decoded or kept.
enum ExternalRouteEvent {
    /// Fixed parts of Darwin's `rt_msghdr`: length, version, type, then flags,
    /// address bits, process, sequence and error at their stable offsets.
    private static let header = 92
    private static let version: UInt8 = 5

    /// False only for messages that cannot change an IPv4 snapshot. Anything short,
    /// unknown or of another version counts as a change.
    static func matters(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count >= 28, bytes[2] == version else { return true }
        switch bytes[3] {
        case 0x4, 0x5, 0x7, 0x8, 0xf, 0x10: // GET, LOSING, MISS, LOCK, NEWMADDR, DELMADDR
            return false
        case 0x1, 0x2, 0x3: // ADD, DELETE, CHANGE
            if bytes.loadUnaligned(fromByteOffset: 24, as: Int32.self) != 0 { return false } // Refused.
            let addresses = bytes.loadUnaligned(fromByteOffset: 12, as: Int32.self)
            guard addresses & 1 != 0, bytes.count > header + 1 else { return true }
            return bytes[header + 1] != 30 // An IPv6 destination is not part of a snapshot.
        default:
            return true
        }
    }
}

final class ExternalChangeTally: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0
    private var broken = false
    var count: UInt64? { lock.withLock { broken ? nil : value } }
    func note() { lock.withLock { value += 1 } }
    func fail() { lock.withLock { broken = true } }
}

/// Drains a routing socket. Only the number of relevant messages leaves this type.
final class ExternalRouteListener: @unchecked Sendable {
    private let source: any DispatchSourceRead

    /// Takes over `socket` and closes it on `cancel`.
    init(socket: Int32, tally: ExternalChangeTally, queue: DispatchQueue) {
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        nonisolated(unsafe) let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 8)
        source.setEventHandler { [weak self] in
            // Bounded per wake-up; the source fires again while data is left.
            for _ in 0..<256 {
                let length = recv(socket, buffer.baseAddress, buffer.count, Int32(MSG_DONTWAIT))
                if length > 0 {
                    if ExternalRouteEvent.matters(UnsafeRawBufferPointer(rebasing: buffer[0..<length])) { tally.note() }
                    continue
                }
                if length < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { return }
                    // The kernel dropped messages. What they said is unknown.
                    if errno == ENOBUFS { tally.note(); continue }
                }
                tally.fail()
                self?.cancel()
                return
            }
        }
        source.setCancelHandler {
            close(socket)
            buffer.deallocate()
        }
        source.activate()
    }

    func cancel() { source.cancel() }
}

#if os(macOS)
import SystemConfiguration

/// Subscribes to the two places a snapshot is read from: the routing table with its
/// interfaces, and the system's IPv4 and DNS state. It writes to neither.
public final class ExternalNetworkChanges: ExternalChangeCounting, @unchecked Sendable {
    private struct Session {
        let tally: ExternalChangeTally
        let routes: ExternalRouteListener
        let store: SCDynamicStore
    }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "io.github.xiaodou997.VPNSplitter.NetworkChanges", qos: .utility)
    private var session: Session?

    public init() {}
    deinit { stop() }

    public var count: UInt64? { lock.withLock { session?.tally.count } }

    /// Something else that the next capture should look at.
    public func note() { lock.withLock { session?.tally }?.note() }

    public func start() {
        lock.withLock {
            guard session == nil else { return }
            let tally = ExternalChangeTally()
            guard let store = subscribe(tally) else { return }
            let descriptor = socket(PF_ROUTE, SOCK_RAW, 0)
            guard descriptor >= 0, fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
                if descriptor >= 0 { close(descriptor) }
                SCDynamicStoreSetDispatchQueue(store, nil)
                return
            }
            var size: Int32 = 131_072
            _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            session = Session(tally: tally, routes: ExternalRouteListener(socket: descriptor, tally: tally, queue: queue),
                              store: store)
        }
    }

    public func stop() {
        guard let session = lock.withLock({ defer { session = nil }; return session }) else { return }
        session.routes.cancel()
        SCDynamicStoreSetDispatchQueue(session.store, nil)
    }

    private func subscribe(_ tally: ExternalChangeTally) -> SCDynamicStore? {
        // The store keeps the tally alive for as long as it can call back.
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(tally).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<ExternalChangeTally>.fromOpaque($0).retain().toOpaque()) },
            release: { Unmanaged<ExternalChangeTally>.fromOpaque($0).release() }, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter changes" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<ExternalChangeTally>.fromOpaque(info).takeUnretainedValue().note()
        }, &context) else { return nil }
        // The same keys that ExternalSystemSnapshotReader reads.
        let patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/DNS"]
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
        guard SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(store, queue) else { return nil }
        return store
    }
}
#endif
