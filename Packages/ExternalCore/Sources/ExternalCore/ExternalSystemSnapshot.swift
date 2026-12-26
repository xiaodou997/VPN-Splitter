// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import SystemConfiguration
import Darwin
import OSLog
import PolicyCore

/// Synchronous read-only collector. Call off MainActor; callers provide their own isolation.
/// This type exposes no route-write, VPN-control,
/// Keychain, generic command, file-import, resolver-query or packet-capture operation.
public struct ExternalSystemSnapshotReader: Sendable {
    /// Shared by the whole process, so one agreement serves every later capture.
    private static let automatic = ExternalRouteSource(
        native: { try ExternalNativeRouteTable.read().rows }, system: systemRoutes,
        report: { event in
            // A fixed word only. Shows which reader a signed build ended up with.
            Logger(subsystem: "io.github.xiaodou997.VPNSplitter", category: "routes")
                .notice("native_route_table=\(event.word, privacy: .public)")
        })
    /// The behavior before ADR-EX-INT-15. Also the way back: make it the default.
    public static let netstat = ExternalRouteSource(native: nil, system: systemRoutes)
    private let source: ExternalRouteSource
    public init(source: ExternalRouteSource? = nil) { self.source = source ?? Self.automatic }
    private struct NIC: Equatable {
        var addresses: [IPv4Address] = []
        var networks: [IPv4CIDR] = []
        var linkIndex: UInt32?
        var up = false
        var tunnel = false
    }
    public func capture() throws -> ExternalObservation {
        do {
            try Task.checkCancellation()
            let began = ProcessInfo.processInfo.systemUptime
            guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter External read-only" as CFString, nil, nil) else { throw ExternalError.readFailed }
            let before = try values(store)
            let interfaces = try nics()
            let table = try source.open(now: began)
            let paths = try physicalPaths(before, interfaces: interfaces)
            var dns: Set<IPv4Address> = []
            for (key, value) in before where key.hasSuffix("/DNS") {
                guard let fields = value as? [String: Any] else { throw ExternalError.readFailed }
                if let raw = fields["ServerAddresses"] {
                    guard let servers = raw as? [String], servers.count <= 64 else { throw ExternalError.readFailed }
                    for server in servers {
                        if let ip = try? IPv4Address(server) { dns.insert(ip) }
                    }
                }
            }
            // No automatic retry. This is a bounded observation window, not a
            // kernel atomic snapshot.
            try source.confirm(table, now: ProcessInfo.processInfo.systemUptime)
            guard interfaces == (try nics()),
                  NSDictionary(dictionary: before).isEqual(to: try values(store)) else { throw ExternalError.changedDuringRead }
            try Task.checkCancellation()
            return try ExternalObservation(capturedAtUptime: began,
                interfaces: interfaces.keys.sorted().map { name in
                    let nic = interfaces[name]!
                    return ExternalInterface(name: name, isUp: nic.up, isTunnelCandidate: nic.tunnel,
                        addresses: nic.addresses, linkIndex: nic.linkIndex, networks: nic.networks)
                }, physicalPaths: paths, routes: table.routes, observedDNSServers: dns.sorted())
        } catch let error as ExternalRouteParseDiagnostic { throw error }
        catch let error as ExternalError { throw error }
        catch { throw ExternalError.readFailed }
    }
    /// Where the route service sends the names below wildcards to this app (ADR-RULE-WILD-01).
    /// It is no part of the network that a session is compared with.
    public static let ownNamesKey = "State:/Network/Service/io.github.xiaodou997.VPNSplitter.Names/DNS"
    private func values(_ store: SCDynamicStore) throws -> [String: Any] {
        let patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/DNS"]
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
        guard var result = SCDynamicStoreCopyMultiple(store, keys as CFArray, patterns as CFArray) as? [String: Any],
              result.count <= 512 else { throw ExternalError.readFailed }
        result[Self.ownNamesKey] = nil
        return result
    }
    private func physicalPaths(_ state: [String: Any], interfaces: [String: NIC]) throws -> [ExternalPhysicalPath] {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface], all.count <= 128 else { throw ExternalError.readFailed }
        var physical: Set<String> = []
        for item in all {
            guard let name = SCNetworkInterfaceGetBSDName(item) as String?,
                  let kind = SCNetworkInterfaceGetInterfaceType(item) as String? else { continue }
            if kind == (kSCNetworkInterfaceTypeEthernet as String) || kind == (kSCNetworkInterfaceTypeIEEE80211 as String) { physical.insert(name) }
        }
        var result: [ExternalPhysicalPath] = []
        for key in state.keys.sorted() where key.hasPrefix("State:/Network/Service/") && key.hasSuffix("/IPv4") {
            guard let fields = state[key] as? [String: Any] else { throw ExternalError.readFailed }
            guard let name = fields["InterfaceName"] as? String, physical.contains(name),
                  let nic = interfaces[name], nic.up, !nic.tunnel else { continue }
            // An active physical service without a router cannot become an Internet path.
            guard let rawRouter = fields["Router"] else { continue }
            guard let router = rawRouter as? String, let gateway = try? IPv4Address(router),
                  let addresses = fields["Addresses"] as? [String], !addresses.isEmpty,
                  addresses.count <= 64, addresses.allSatisfy({ text in nic.addresses.contains { $0.description == text } }),
                  !nic.networks.isEmpty else { throw ExternalError.readFailed }
            let service = String(key.dropFirst("State:/Network/Service/".count).dropLast("/IPv4".count))
            result.append(.init(service: service, interface: name, gateway: gateway, networks: nic.networks))
        }
        return result
    }
    private func nics() throws -> [String: NIC] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw ExternalError.readFailed }
        defer { freeifaddrs(first) }
        var result: [String: NIC] = [:]
        var indices: [String: UInt32] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        var count = 0
        while let node = cursor {
            count += 1; guard count <= 8192 else { throw ExternalError.limitExceeded }
            let entry = node.pointee; cursor = entry.ifa_next
            guard let socket = entry.ifa_addr else { continue }
            if socket.pointee.sa_family == UInt8(AF_LINK) {
                // Read from this getifaddrs snapshot, without a second name lookup.
                guard let offset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_index),
                      Int(socket.pointee.sa_len) >= offset + MemoryLayout<UInt16>.size else {
                    throw ExternalError.readFailed
                }
                let index = UnsafeRawPointer(socket).loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                let name = String(cString: entry.ifa_name)
                if let old = indices[name], old != index { throw ExternalError.changedDuringRead }
                indices[name] = UInt32(index)
                continue
            }
            guard socket.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.ifa_name)
            var nic = result[name] ?? NIC()
            nic.up = entry.ifa_flags & UInt32(IFF_UP) != 0
            nic.tunnel = entry.ifa_flags & UInt32(IFF_POINTOPOINT) != 0 || name.hasPrefix("utun") || name.hasPrefix("tun")
            let address = UnsafeRawPointer(socket).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            let ip = IPv4Address(rawValue: UInt32(bigEndian: address.s_addr))
            nic.addresses.append(ip)
            if let mask = entry.ifa_netmask, mask.pointee.sa_family == UInt8(AF_INET) {
                let raw = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                let bits = UInt32(bigEndian: raw); let prefix = bits.nonzeroBitCount
                guard prefix > 0, bits == UInt32.max << (32 - prefix) else { throw ExternalError.readFailed }
                nic.networks.append(try IPv4CIDR(address: ip, prefixLength: prefix))
            }
            nic.addresses = Array(Set(nic.addresses)).sorted(); nic.networks = Array(Set(nic.networks)).sorted()
            result[name] = nic
        }
        for (name, index) in indices { result[name]?.linkIndex = index }
        return result
    }
    @Sendable private static func systemRoutes() throws -> Set<ExternalRoute> {
        try ExternalRouteTable.parseDiagnosing(readRoutes())
    }
    private static func readRoutes() throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-rn", "-f", "inet"]
        process.environment = ["LC_ALL": "C", "LANG": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let output = Pipe(); process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { throw ExternalError.readFailed }
        try? output.fileHandleForWriting.close()
        defer {
            try? output.fileHandleForReading.close()
            if process.isRunning {
                // Only this fixed read-only child is terminated on failure.
                process.terminate()
                if exited.wait(timeout: .now() + .milliseconds(200)) == .timedOut, process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                    process.waitUntilExit()
                }
            }
        }
        let deadline = DispatchTime.now() + .seconds(3)
        let bytes = try readTablePipe(output.fileHandleForReading.fileDescriptor, deadline: deadline)
        // Pipe EOF may precede exit. A termination callback avoids a second
        // Foundation run-loop wait after the child has already been reaped.
        while true {
            guard !Task.isCancelled, DispatchTime.now() < deadline else { throw ExternalError.readFailed }
            if exited.wait(timeout: min(deadline, .now() + .milliseconds(20))) == .success { break }
        }
        guard !Task.isCancelled, process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw ExternalError.readFailed
        }
        return bytes
    }

    /// Internal for synthetic pipe tests. The caller owns the descriptor.
    static func readTablePipe(_ fd: Int32, deadline: DispatchTime) throws -> Data {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw ExternalError.readFailed }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            let now = DispatchTime.now()
            guard !Task.isCancelled, now < deadline else { throw ExternalError.readFailed }
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n == 0 { return bytes }
            if n > 0 {
                guard n <= ExternalRouteTable.maximumBytes - bytes.count else { throw ExternalError.limitExceeded }
                bytes.append(buffer, count: n)
                continue
            }
            if errno == EINTR { continue }
            guard errno == EAGAIN || errno == EWOULDBLOCK else { throw ExternalError.readFailed }
            // Wake on data or EOF. The finite slice bounds cancellation latency.
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
            let ready = Darwin.poll(&event, 1, Int32(min(10, remaining + 1)))
            if ready < 0 && errno != EINTR { throw ExternalError.readFailed }
            if event.revents & Int16(POLLERR | POLLNVAL) != 0 { throw ExternalError.readFailed }
        }
    }
}
#endif
