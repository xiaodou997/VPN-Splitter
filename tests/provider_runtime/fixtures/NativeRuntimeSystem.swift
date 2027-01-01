// SPDX-License-Identifier: MIT
// TEST DOUBLE of the NetworkExtension classes the run touches: nothing reaches a system.
import Foundation

public final class Trace: @unchecked Sendable {
    public static let shared = Trace()
    private let lock = NSLock()
    private var events: [String] = []
    private var held: (@Sendable ((any Error)?) -> Void)?
    public var holdsSettings = false
    public var refusesSettings = false
    public func record(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
    public func read() -> [String] { lock.lock(); defer { lock.unlock() }; return events }
    public func reset() { lock.lock(); events = []; held = nil; holdsSettings = false; refusesSettings = false; lock.unlock() }
    public func release() { lock.lock(); let reply = held; held = nil; lock.unlock(); reply?(nil) }
    fileprivate func answer(_ reply: @escaping @Sendable ((any Error)?) -> Void, clearing: Bool) {
        lock.lock(); let hold = holdsSettings && !clearing, refuse = refusesSettings && !clearing
        if hold { held = reply }
        lock.unlock()
        // Like the system: on a queue that is not the main one.
        if !hold { DispatchQueue.global().async { reply(refuse ? NSError(domain: "synthetic", code: 1) : nil) } }
    }
}
public final class NEIPv4Route {
    public let destinationAddress: String, destinationSubnetMask: String
    public init(destinationAddress: String, subnetMask: String) {
        self.destinationAddress = destinationAddress; destinationSubnetMask = subnetMask
    }
}
public final class NEIPv4Settings {
    public let addresses: [String], subnetMasks: [String]
    public var includedRoutes: [NEIPv4Route]?, excludedRoutes: [NEIPv4Route]?
    public init(addresses: [String], subnetMasks: [String]) { self.addresses = addresses; self.subnetMasks = subnetMasks }
}
public final class NEIPv6Route {
    public let destinationAddress: String, destinationNetworkPrefixLength: NSNumber
    public init(destinationAddress: String, networkPrefixLength: NSNumber) {
        self.destinationAddress = destinationAddress; destinationNetworkPrefixLength = networkPrefixLength
    }
}
public final class NEIPv6Settings {
    public let addresses: [String]
    public var includedRoutes: [NEIPv6Route]?, excludedRoutes: [NEIPv6Route]?
    public init(addresses: [String], networkPrefixLengths: [NSNumber]) { self.addresses = addresses }
}
public final class NEDNSSettings {
    public var searchDomains: [String]?, matchDomains: [String]?, matchDomainsNoSearch = false
    public let servers: [String]
    public init(servers: [String]) { self.servers = servers }
}
public final class NEPacketTunnelNetworkSettings {
    public let tunnelRemoteAddress: String
    public var ipv4Settings: NEIPv4Settings?, ipv6Settings: NEIPv6Settings?, dnsSettings: NEDNSSettings?, mtu: NSNumber?, tunnelOverheadBytes: NSNumber?
    public init(tunnelRemoteAddress: String) { self.tunnelRemoteAddress = tunnelRemoteAddress }
}
public enum NETunnelProviderRoutingMethod: Int, Sendable { case destinationIP = 1, sourceApplication }
/// Both ends of the tunnel in memory: what the Mac sends, and what came for it.
public final class NEPacketTunnelFlow: @unchecked Sendable {
    public typealias Reader = @Sendable ([Data], [NSNumber]) -> Void
    private let lock = NSLock()
    private var reader: Reader?, waiting: [Data] = [], arrived: [Data] = []
    private var rejectNext = false
    fileprivate init() {}
    public func readPackets(completionHandler: @escaping Reader) {
        lock.lock(); precondition(reader == nil); reader = completionHandler; lock.unlock()
        send([])
    }
    public func rejectNextWrite() { lock.withLock { rejectNext = true } }
    public func writePackets(_ packets: [Data], withProtocols protocols: [NSNumber]) -> Bool {
        precondition(protocols.count == packets.count && zip(packets, protocols).allSatisfy { $1.int32Value == Self.family($0) })
        lock.lock(); defer { lock.unlock() }
        if rejectNext { rejectNext = false; return false }
        arrived += packets
        return true
    }
    private static func family(_ packet: Data) -> Int32 { packet.first.map { $0 >> 4 } == 6 ? AF_INET6 : AF_INET }
    /// Like the system: what is sent before the extension asks for it waits.
    public func send(_ packets: [Data], duplicate: Bool = false) {
        lock.lock(); waiting += packets
        guard !waiting.isEmpty, let reply = reader else { lock.unlock(); return }
        let batch = waiting; waiting = []; reader = nil; lock.unlock()
        let protocols = batch.map { NSNumber(value: Self.family($0)) }
        reply(batch, protocols)
        if duplicate { reply(batch, protocols) }
    }
    public var received: [Data] { lock.lock(); defer { lock.unlock() }; return arrived }
    public var pendingRead: Bool { lock.lock(); defer { lock.unlock() }; return reader != nil }
}
public final class NEPacketTunnelProvider: @unchecked Sendable {
    public let packetFlow = NEPacketTunnelFlow()
    public var routingMethod = NETunnelProviderRoutingMethod.destinationIP
    public var reasserting = false { didSet { Trace.shared.record("reasserting=\(reasserting)") } }
    public init() {}
    public func setTunnelNetworkSettings(_ value: NEPacketTunnelNetworkSettings?,
                                         completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
        let ip = value?.ipv4Settings
        func list(_ routes: [NEIPv4Route]?) -> String { (routes ?? []).map(\.destinationAddress).joined(separator: ",") }
        let excluded = list(ip?.excludedRoutes), dns = value?.dnsSettings.map { dns in
            let domains = dns.matchDomains ?? []
            return " " + dns.servers.joined(separator: ",") + (domains == [""] ? "" : " for " + domains.joined(separator: ","))
        }
        Trace.shared.record(value == nil ? "clear" : "apply " + list(ip?.includedRoutes) +
            (excluded.isEmpty ? "" : " - " + excluded) + (excluded.isEmpty && dns == nil ? "" : " dns" + (dns ?? "")))
        if let value {
            func list(_ routes: [NEIPv6Route]?) -> String { (routes ?? []).map { "\($0.destinationAddress)/\($0.destinationNetworkPrefixLength)" }.joined(separator: ",") }
            Trace.shared.record("six " + (value.ipv6Settings.map { "\($0.addresses.joined(separator: ",")) \(list($0.includedRoutes)) - \(list($0.excludedRoutes))" } ?? "none"))
        }
        if let completionHandler { Trace.shared.answer(completionHandler, clearing: value == nil) }
    }
    public func cancelTunnelWithError(_ error: (any Error)?) { Trace.shared.record("cancel \((error as NSError?)?.code ?? 0)") }
}
