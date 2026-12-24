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
public final class NEIPv6Settings {}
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
public final class NEPacketTunnelProvider: @unchecked Sendable {
    public var routingMethod = NETunnelProviderRoutingMethod.destinationIP
    public var reasserting = false { didSet { Trace.shared.record("reasserting=\(reasserting)") } }
    public init() {}
    public func setTunnelNetworkSettings(_ value: NEPacketTunnelNetworkSettings?,
                                         completionHandler: (@Sendable ((any Error)?) -> Void)? = nil) {
        let ip = value?.ipv4Settings
        func list(_ routes: [NEIPv4Route]?) -> String { (routes ?? []).map(\.destinationAddress).joined(separator: ",") }
        let excluded = list(ip?.excludedRoutes), dns = value?.dnsSettings.map { " " + $0.servers.joined(separator: ",") } ?? ""
        Trace.shared.record(value == nil ? "clear" : "apply " + list(ip?.includedRoutes) +
            (excluded.isEmpty ? "" : " - " + excluded + " dns" + dns))
        if let completionHandler { Trace.shared.answer(completionHandler, clearing: value == nil) }
    }
    public func cancelTunnelWithError(_ error: (any Error)?) { Trace.shared.record("cancel \((error as NSError?)?.code ?? 0)") }
}
