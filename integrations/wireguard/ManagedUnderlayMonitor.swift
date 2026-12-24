// SPDX-License-Identifier: MIT
import Foundation
import SystemConfiguration
import Darwin
import PolicyCore
import ProviderConfiguration

/// Read-only observations. No shell, DNS query, guessed en0, saved gateway replay,
/// private packetFlow access, or route writes. Unsupported/ambiguous paths fail.
struct ManagedUnderlaySnapshot: Equatable, Sendable {
    struct Address: Equatable, Sendable { let address: String; let prefix: Int }
    let service: String
    let interface: String
    let gateway: String
    let addresses: [Address]
    let mtu: Int

    func constraints(context: PlanContext) throws -> IPv4ConstraintInput {
        var values = [InfrastructureRequirement(id: "physical-gateway", role: .physicalGateway,
                                               cidr: try IPv4CIDR(gateway + "/32"))]
        for (index, address) in addresses.enumerated() {
            values.append(.init(id: "physical-lan-\(index)", role: .physicalLAN,
                cidr: try IPv4CIDR(address.address + "/\(address.prefix)")))
        }
        for (index, text) in ["0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3"].enumerated() {
            values.append(.init(id: "reserved-\(index)", role: .systemReserved, cidr: try IPv4CIDR(text)))
        }
        return .init(context: context, infrastructure: values)
    }
    /// 80 bytes are the WireGuard and IP headers. A larger configured value would only
    /// be fragmented on this network.
    func resolvedMTU(_ configured: Int?) throws -> Int {
        let value = min(configured ?? 1280, mtu - 80)
        guard value >= 576 else { throw ManagedRunFailure.network }
        return value
    }
}

/// The physical network under the tunnel, read again after each system notification.
/// Nothing is polled. A network that cannot be used is a value like any other: the
/// session waits and goes on when a usable one is back.
@MainActor
final class ManagedUnderlayMonitor {
    typealias State = Result<ManagedUnderlaySnapshot, ManagedRunFailure>
    private(set) var state: State = .failure(.network)
    private var store: SCDynamicStore?
    private var changed: (() -> Void)?
    private var pending: Task<Void, Never>?

    /// `changed` is called for later differences only.
    func start(changed: @escaping () -> Void) throws {
        guard store == nil else { throw ManagedRunFailure.unavailable }
        self.changed = changed
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter underlay" as CFString, { _, _, info in
            guard let info else { return }
            // Delivered on the main queue; stop() ends delivery before this object can go.
            MainActor.assumeIsolated { Unmanaged<ManagedUnderlayMonitor>.fromOpaque(info).takeUnretainedValue().schedule() }
        }, &context),
              SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/IPv4"] as CFArray,
                  ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Interface/[^/]+/(IPv4|Link)"] as CFArray),
              SCDynamicStoreSetDispatchQueue(store, .main) else { throw ManagedRunFailure.unavailable }
        self.store = store
        state = Self.capture(rejectTunnels: true)
    }
    func stop() {
        pending?.cancel(); pending = nil; changed = nil
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }
    /// One switch of networks arrives as several notifications.
    private func schedule() {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, self.store != nil else { return }
            let next = Self.capture(rejectTunnels: false)
            guard next != self.state else { return }
            self.state = next
            self.changed?()
        }
    }
    private static func capture(rejectTunnels: Bool) -> State {
        do { return .success(try read(rejectTunnels: rejectTunnels)) }
        catch { return .failure(error as? ManagedRunFailure ?? .network) }
    }
    private static func read(rejectTunnels: Bool) throws -> ManagedUnderlaySnapshot {
        guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter underlay read" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let service = global["PrimaryService"] as? String,
              let name = global["PrimaryInterface"] as? String,
              !service.isEmpty, service.utf8.count <= 128, name.utf8.count <= 32 else { throw ManagedRunFailure.network }
        if rejectTunnels && ["utun", "tun", "ppp", "ipsec"].contains(where: name.hasPrefix) { throw ManagedRunFailure.otherVPN }
        guard let values = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any],
              values["InterfaceName"] as? String == name,
              let router = values["Router"] as? String, (try? IPv4Address(router)) != nil,
              let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let physical = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              let kind = SCNetworkInterfaceGetInterfaceType(physical) as String?,
              [kSCNetworkInterfaceTypeEthernet as String, kSCNetworkInterfaceTypeIEEE80211 as String].contains(kind) else {
            throw ManagedRunFailure.network
        }
        var mtu: Int32 = 0
        guard SCNetworkInterfaceCopyMTU(physical, &mtu, nil, nil), mtu >= 656 else { throw ManagedRunFailure.network }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw ManagedRunFailure.network }
        defer { freeifaddrs(first) }
        var addresses: [ManagedUnderlaySnapshot.Address] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let item = cursor {
            let entry = item.pointee; cursor = entry.ifa_next
            guard let socket = entry.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let interface = String(cString: entry.ifa_name)
            if rejectTunnels && (interface.hasPrefix("utun") || interface.hasPrefix("tun") ||
                                entry.ifa_flags & UInt32(IFF_POINTOPOINT) != 0) {
                throw ManagedRunFailure.otherVPN
            }
            guard interface == name, let mask = entry.ifa_netmask,
                  mask.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let ip = UnsafeRawPointer(socket).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            let netmask = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            let bits = UInt32(bigEndian: netmask.s_addr)
            let prefix = bits.nonzeroBitCount
            guard prefix > 0, bits == (UInt32.max << (32 - prefix)) else { throw ManagedRunFailure.network }
            addresses.append(.init(address: IPv4Address(rawValue: UInt32(bigEndian: ip.s_addr)).description, prefix: prefix))
        }
        guard !addresses.isEmpty, addresses.count <= 16 else { throw ManagedRunFailure.network }
        addresses.sort { $0.address == $1.address ? $0.prefix < $1.prefix : $0.address < $1.address }
        // Read the global selection again; reject a change during this observation.
        guard let after = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? NSDictionary,
              after.isEqual(to: global) else { throw ManagedRunFailure.network }
        return .init(service: service, interface: name, gateway: router, addresses: addresses, mtu: Int(mtu))
    }
}
