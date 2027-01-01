// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// A UDP flow's remote peer, used as the NAT table key. The provider derives
/// it from each datagram's NWEndpoint; it is never logged or persisted.
public struct ExternalFlowUDPEndpoint: Hashable, Sendable {
    // Two 64-bit halves keep the same alignment as a String on arm64. No
    // additional endpoint table or Network framework dependency in the relay.
    package enum Address: Hashable, Sendable {
        case v4(UInt32), v6(UInt64, UInt64), text(String)

        package static func ipv6(_ raw: UInt128) -> Self? {
            // Network can render the low 32 bits as dotted IPv4 or even
            // reconstruct a mapped literal as IPv4. Keep those keys textual.
            guard raw >> 32 != 0, raw >> 32 != 0xffff else { return nil }
            return .v6(UInt64(raw >> 64), UInt64(truncatingIfNeeded: raw))
        }
    }
    package let address: Address
    public let port: UInt16

    package init(address: Address, port: UInt16) {
        self.address = address
        self.port = port
    }

    public var host: String {
        switch address {
        case .v4(let raw): IPv4Address(rawValue: raw).description
        case .v6(let high, let low): IPv6Address(rawValue: UInt128(high) << 64 | UInt128(low)).description
        case .text(let name): name
        }
    }

    public init(host: String, port: UInt16) {
        // Preserve text spelling and equality, including noncanonical names.
        if (7...15).contains(host.utf8.count), host.utf8.allSatisfy({ $0 == UInt8(ascii: ".") || (48...57).contains($0) }),
           let ip = try? IPv4Address(host) {
            self.init(address: .v4(ip.rawValue), port: port)
        } else if host.utf8.count <= 39, host.utf8.contains(UInt8(ascii: ":")), let ip = try? IPv6Address(host),
                  let binary = Address.ipv6(ip.rawValue), ip.description == host {
            self.init(address: binary, port: port)
        } else {
            self.init(address: .text(host), port: port)
        }
    }
}

public struct ExternalFlowUDPDatagram: Sendable, Equatable {
    public let endpoint: ExternalFlowUDPEndpoint
    public let data: Data
    public init(endpoint: ExternalFlowUDPEndpoint, data: Data) {
        self.endpoint = endpoint
        self.data = data
    }
}

/// App-flow side of a UDP relay. UDP itself has no EOF, but the app closes its
/// socket: `readDatagrams` returns nil once either side has ended the flow.
/// Implementations must be cancellation-safe: after `close()` every pending and
/// future read returns nil or throws. No payload may be logged or persisted by
/// implementations.
public protocol ExternalFlowUDPDatagramSource: Sendable {
    /// Returns nil once the flow has ended. An empty batch means that nothing
    /// in it could be relayed; it is not activity.
    func readDatagrams() async throws -> [ExternalFlowUDPDatagram]?
    /// Writes response datagrams back to the app, preserving source endpoints.
    func writeDatagrams(_ datagrams: [ExternalFlowUDPDatagram]) async throws
    /// Prepare once per upstream association. Each write still awaits the app.
    func responseWriter(for endpoint: ExternalFlowUDPEndpoint) -> @Sendable (Data) async throws -> Void
    func close() async
}

public extension ExternalFlowUDPDatagramSource {
    func responseWriter(for endpoint: ExternalFlowUDPEndpoint) -> @Sendable (Data) async throws -> Void {
        { data in try await self.writeDatagrams([.init(endpoint: endpoint, data: data)]) }
    }
}

/// One upstream UDP association for a single remote endpoint (provider backs
/// this with an NWConnection bound to the physical interface).
public protocol ExternalFlowUDPLink: Sendable {
    func send(_ data: Data) async throws
    /// Returns nil once the link is closed locally; UDP has no EOF.
    func receive() async throws -> Data?
    func close() async
}

public protocol ExternalFlowUDPLinkFactory: Sendable {
    /// Creates and establishes a link for an endpoint without one. Several
    /// endpoints may be in progress together; must return after cancellation.
    func makeLink(endpoint: ExternalFlowUDPEndpoint) async throws -> any ExternalFlowUDPLink
}

public struct ExternalFlowUDPRelayLimits: Sendable, Equatable {
    /// Every public endpoint may need an address of its own, and the session
    /// has a limited number. One flow must not take many of them.
    public var maxEndpointsPerFlow: Int
    /// With all places taken, an endpoint that is quiet for this long gives its
    /// place to a new one.
    public var endpointQuiet: TimeInterval
    public var maxDatagramBytes: Int
    public var idleTimeout: TimeInterval
    public static let `default` = Self()
    public init(maxEndpointsPerFlow: Int = 8, endpointQuiet: TimeInterval = 10,
                maxDatagramBytes: Int = 65_535, idleTimeout: TimeInterval = 75) {
        self.maxEndpointsPerFlow = maxEndpointsPerFlow
        self.endpointQuiet = endpointQuiet
        self.maxDatagramBytes = maxDatagramBytes
        self.idleTimeout = idleTimeout
    }

    /// Traffic can only move expiry forward. Leave one normal interval for
    /// the last check so system coalescing of a long sleep is less likely to
    /// delay expiry. The relay always rechecks the latest activity on wake.
    func idleWait(since activity: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Duration {
        let remaining = Duration.seconds(idleTimeout) - (now - activity)
        let interval = Duration.seconds(max(0.05, min(5, idleTimeout / 2)))
        if remaining > interval * 2 { return remaining - interval }
        return remaining > .zero ? remaining : interval
    }
}

/// Endpoint-keyed bounded UDP relay (ADR-EX-FLOW-03). Inbound datagrams are
/// grouped by remote endpoint; each endpoint gets one upstream link created
/// lazily by the factory, and responses are written back to the source with
/// the originating endpoint preserved. Links are created side by side, so a
/// slow endpoint delays only its own datagrams (ADR-EX-FLOW-12). The end of the
/// app flow or the idle timeout yields `.completed`. A failed link drops the
/// datagrams of that endpoint and fails the flow only when no other endpoint is
/// left. With all places taken, a new endpoint replaces the longest quiet one
/// or, if none is quiet, only its own datagrams are dropped (ADR-EX-FLOW-13).
/// Any other read/write error or oversized datagram closes everything and
/// yields `.failed` (fail-closed); `cancel()` yields `.cancelled`. Datagrams
/// are never handed to another path.
public actor ExternalFlowUDPRelay {
    /// Waiting datagrams per endpoint, next to a byte bound of one datagram of
    /// maximum size. Excess is dropped like in any full UDP buffer.
    private static let maxWaiting = 64

    private enum StageResult: Sendable {
        case inboundEnded, idleExpired, failed
    }

    private struct LinkEntry {
        let connect: Task<Void, Never>
        var lastActivity: ContinuousClock.Instant
        var link: (any ExternalFlowUDPLink)?
        var responses: Task<Void, Never>?
        /// Order is kept: nothing is sent directly before this is drained.
        var waiting: [Data] = []
        var waitingBytes = 0

        mutating func outgoing(_ data: Data, at now: ContinuousClock.Instant, byteLimit: Int) -> (any ExternalFlowUDPLink)? {
            lastActivity = now
            if responses != nil { return link }
            if waiting.count < ExternalFlowUDPRelay.maxWaiting, waitingBytes + data.count <= byteLimit {
                waiting.append(data)
                waitingBytes += data.count
            }
            return nil
        }

        mutating func dequeue() -> Data? {
            guard !waiting.isEmpty else { return nil }
            let data = waiting.removeFirst()
            waitingBytes -= data.count
            return data
        }
    }

    private let source: any ExternalFlowUDPDatagramSource
    private let factory: any ExternalFlowUDPLinkFactory
    private let limits: ExternalFlowUDPRelayLimits
    private var links: [ExternalFlowUDPEndpoint: LinkEntry] = [:]
    private var stopping: [Task<Void, Never>] = []
    private var lastActivity: ContinuousClock.Instant
    private var cancelRequested = false
    private var failed = false
    private var response: ExternalFlowResponseNotice

    public init(source: any ExternalFlowUDPDatagramSource,
                factory: any ExternalFlowUDPLinkFactory,
                limits: ExternalFlowUDPRelayLimits = .default,
                onResponse: (@Sendable (ContinuousClock.Instant) -> Void)? = nil) {
        self.response = ExternalFlowResponseNotice(onResponse)
        self.source = source
        self.factory = factory
        self.limits = limits
        self.lastActivity = .now
    }

    public func run() async -> ExternalFlowRelayOutcome {
        let stage = await withTaskGroup(of: StageResult.self, returning: StageResult.self) { group in
            group.addTask { await self.inboundLoop() }
            group.addTask { await self.watchdog() }
            var first: StageResult?
            for await result in group {
                guard first == nil else { continue }
                first = result
                if result == .failed { self.failed = true }
                await self.closeAll()
                group.cancelAll()
            }
            return first ?? .failed
        }
        await closeAll()
        // The caller releases the flow's addresses next. An attempt that is
        // still running could otherwise claim one for a flow that has ended.
        for task in stopping { await task.value }
        if cancelRequested { return .cancelled }
        if failed || stage == .failed { return .failed }
        return .completed
    }

    /// Unblocks in-flight reads by closing the source and every link; `run()`
    /// then returns `.cancelled`. Safe to call more than once.
    public func cancel() {
        guard !cancelRequested else { return }
        cancelRequested = true
        Task { await self.closeAll() }
    }

    private func noteActivity(_ endpoint: ExternalFlowUDPEndpoint) {
        lastActivity = .now
        links[endpoint]?.lastActivity = lastActivity
    }
    private var ended: Bool { cancelRequested || failed || Task.isCancelled }

    /// true is never returned: the stage result says how the loop ended.
    private func inboundLoop() async -> StageResult {
        do {
            while true {
                try Task.checkCancellation()
                if cancelRequested || failed { return .inboundEnded }
                guard let datagrams = try await source.readDatagrams() else { return .inboundEnded }
                for datagram in datagrams {
                    guard datagram.data.count <= limits.maxDatagramBytes else { return .failed }
                    guard !ended else { return .inboundEnded }
                    if let link = route(datagram) { try await link.send(datagram.data) }
                }
            }
        } catch {
            return cancelRequested || failed ? .inboundEnded : .failed
        }
    }

    /// The link to send on now, or nil when the datagram was queued behind a
    /// link in progress or dropped for lack of room. Never suspends the inbound
    /// loop for another endpoint.
    private func route(_ datagram: ExternalFlowUDPDatagram) -> (any ExternalFlowUDPLink)? {
        let endpoint = datagram.endpoint
        lastActivity = .now
        if let index = links.index(forKey: endpoint) {
            return links.values[index].outgoing(datagram.data, at: lastActivity, byteLimit: limits.maxDatagramBytes)
        }
        guard links.count < limits.maxEndpointsPerFlow || retireQuietEndpoint() else { return nil }
        // inboundLoop already checked the size of this first datagram.
        links[endpoint] = LinkEntry(connect: Task { await self.connect(endpoint) }, lastActivity: lastActivity,
                                    waiting: [datagram.data], waitingBytes: datagram.data.count)
        return nil
    }

    /// Only an established link can go. Cancelling its response task first
    /// keeps the end of that link from counting as a failure of the flow.
    private func retireQuietEndpoint() -> Bool {
        let quiet = links.filter {
            $0.value.responses != nil && lastActivity - $0.value.lastActivity >= .seconds(limits.endpointQuiet)
        }
        guard let oldest = quiet.min(by: { $0.value.lastActivity < $1.value.lastActivity }),
              let entry = links.removeValue(forKey: oldest.key) else { return false }
        entry.responses?.cancel()
        Task { await entry.link?.close() }
        return true
    }

    private func connect(_ endpoint: ExternalFlowUDPEndpoint) async {
        let link: any ExternalFlowUDPLink
        do { link = try await factory.makeLink(endpoint: endpoint) } catch {
            guard !ended else { return }
            links[endpoint] = nil
            if links.isEmpty { noteFailure() }
            return
        }
        // `closeAll` empties the table. A link it did not see is closed here.
        guard !ended, links[endpoint] != nil else { await link.close(); return }
        links[endpoint]?.link = link
        do {
            while let data = links[endpoint]?.dequeue() {
                try await link.send(data)
            }
            guard !ended, links[endpoint] != nil else { return }
            links[endpoint]?.responses = Task { await self.responseLoop(endpoint: endpoint, link: link) }
        } catch { if !ended { noteFailure() } }
    }

    private func responseLoop(endpoint: ExternalFlowUDPEndpoint,
                              link: any ExternalFlowUDPLink) async {
        let write = source.responseWriter(for: endpoint)
        do {
            while true {
                if ended { return }
                guard let data = try await link.receive(), !ended else { return }
                guard data.count <= limits.maxDatagramBytes else { noteFailure(); return }
                noteActivity(endpoint)
                try await write(data)
                guard !ended else { return }
                noteActivity(endpoint)
                // All endpoint loops share one actor-isolated notice.
                response.delivered(at: lastActivity)
            }
        } catch {
            if !ended { noteFailure() }
        }
    }

    private func noteFailure() {
        failed = true
        Task { await self.closeAll() }
    }

    /// Idle expiry is the normal end of a UDP relay; everything else here is
    /// teardown noise and reported neutrally so the first stage result wins.
    private func watchdog() async -> StageResult {
        while !Task.isCancelled && !cancelRequested && !failed {
            try? await Task.sleep(for: limits.idleWait(since: lastActivity))
            if Task.isCancelled || cancelRequested || failed { return .inboundEnded }
            if ContinuousClock.now - lastActivity >= .seconds(limits.idleTimeout) {
                return .idleExpired
            }
        }
        return .inboundEnded
    }

    private func closeAll() async {
        let entries = Array(links.values)
        links.removeAll()
        stopping += entries.map(\.connect)
        for entry in entries { entry.connect.cancel(); entry.responses?.cancel() }
        await source.close()
        for entry in entries { await entry.link?.close() }
    }
}
