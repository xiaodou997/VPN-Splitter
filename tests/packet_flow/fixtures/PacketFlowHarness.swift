// SPDX-License-Identifier: MIT
// Real Swift pump -> real C ABI -> real Go queues/tun -> FAKE plaintext echo engine.
// Admission is the real one. Framework, model, lifecycle and engine doubles are explicit.
import Foundation
import Dispatch
import NetworkExtension
import ProviderConfiguration
import PolicyCore
import WireGuardKit
import WireGuardKitGo
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var flag = true
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func revoke() { lock.lock(); flag = false; lock.unlock() }
}
final class Failures: @unchecked Sendable {
    private let lock = NSLock(); private var observed: [SplitterPacketFlowError] = []
    func add(_ error: SplitterPacketFlowError) { lock.lock(); observed.append(error); lock.unlock() }
    var values: [SplitterPacketFlowError] { lock.lock(); defer { lock.unlock() }; return observed }
}
final class Traffic: @unchecked Sendable {
    private let lock = NSLock(); private var bytes = [0, 0]
    func add(_ sent: Int, _ received: Int) { lock.lock(); bytes[0] += sent; bytes[1] += received; lock.unlock() }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return bytes }
}
@main
struct PacketFlowHarness {
    static func main() throws {
        let privateKey = Data(repeating: 1, count: 32).base64EncodedString()
        let publicKey = Data(repeating: 2, count: 32).base64EncodedString()
        let psk = Data(repeating: 3, count: 32).base64EncodedString()
        let config = """
        [Interface]
        PrivateKey = \(privateKey)
        Address = 10.55.0.2/24
        ListenPort = 0
        MTU = 1420
        [Peer]
        PublicKey = \(publicKey)
        PresharedKey = \(psk)
        AllowedIPs = 10.99.0.0/16, 10.88.0.7
        Endpoint = 198.51.100.20:51820
        PersistentKeepalive = off # explicit zero, no secret
        """
        var scenarios = 0
        func scenario(_ name: String, _ body: () throws -> Void) throws {
            try body(); scenarios += 1; print("packet-flow-case=PASS \(name)")
        }
        func wait(_ condition: () -> Bool) {
            let end = ProcessInfo.processInfo.systemUptime + 3
            while !condition() {
                precondition(ProcessInfo.processInfo.systemUptime < end, "fixture deadline exceeded")
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        func native(_ text: String? = nil) throws -> ManagedWireGuardNativeInput {
            try ManagedWireGuardNativeInput(ManagedWireGuardInput.prepare(configuration: Data((text ?? config).utf8),
                policyArchive: ManagedWireGuardInput.encodeIncludePolicy("10.99.1.0/24")))
        }
        func start(_ provider: NEPacketTunnelProvider, live: Flag = Flag(), failure: Failures = Failures(), configuration: TunnelConfiguration? = nil, mtu: Int = 1420, traffic: Traffic = Traffic(), refuse: @escaping @Sendable (Data) -> Data? = { $0[0] >> 4 == 6 ? Data() : nil }) throws -> SplitterPacketFlowBackend {
            try SplitterPacketFlowBackend.start(provider: provider, configuration: configuration ?? native().makeConfiguration(servers: [nil]), mtu: mtu, isCurrent: { live.value }, refuse: refuse, count: { traffic.add($0, $1) }, failure: { failure.add($0) })
        }
        func packet(_ byte: UInt8 = 7) -> Data {
            var p = Data(repeating: byte, count: 64); p[0] = 0x45; p[2] = 0; p[3] = 64; return p
        }
        try scenario("native-fields-and-all-keys") {
            let value = try native(); let c = try value.makeConfiguration(servers: [nil])
            precondition(c.interface.privateKey.base64Key == privateKey)
            precondition(c.peers[0].publicKey.base64Key == publicKey && c.peers[0].preSharedKey?.base64Key == psk)
            precondition(c.interface.addresses[0].stringRepresentation == "10.55.0.2/24")
            precondition(c.peers[0].allowedIPs.map(\.stringRepresentation) == ["10.99.0.0/16", "10.88.0.7/32"])
            precondition(c.interface.listenPort == 0 && c.interface.mtu == 1420 && c.peers[0].persistentKeepAlive == 0)
            precondition(value.rules.policy.rules.count == 1 && value.serverNames == [nil])
        }
        try scenario("bom-crlf-off-normalization") {
            let value = try native("\u{feff}" + config.replacingOccurrences(of: "\n", with: "\r\n"))
            let c = try value.makeConfiguration(servers: [nil]); precondition(c.peers[0].persistentKeepAlive == 0)
        }
        try scenario("fresh-reference-and-redaction") {
            let value = try native(); let c = try value.makeConfiguration(servers: [nil]); c.peers.removeAll(); c.interface.addresses.removeAll()
            let again = try value.makeConfiguration(servers: [nil]); precondition(again.peers.count == 1 && again.interface.addresses.count == 1)
            precondition(Mirror(reflecting: value).children.isEmpty && !String(reflecting: value).contains(privateKey))
        }
        try scenario("dns-and-peers-with-ipv6-alone-are-left-out") {
            let second = Data(repeating: 4, count: 32).base64EncodedString(), third = Data(repeating: 5, count: 32).base64EncodedString()
            let value = try native("""
            [Interface]
            PrivateKey = \(privateKey)
            Address = 10.55.0.2/24, fd00::2/64
            DNS = 1.1.1.1, fd00::53, corp.example
            [Peer]
            PublicKey = \(publicKey)
            AllowedIPs = 0.0.0.0/0, ::/0
            Endpoint = vpn.example.com:51820
            [Peer]
            PublicKey = \(third)
            AllowedIPs = fd00:1::/64
            Endpoint = [2001:db8::1]:51820
            [Peer]
            PublicKey = \(second)
            AllowedIPs = 10.77.0.0/16
            Endpoint = 198.51.100.30:51821
            """)
            precondition(value.serverNames == ["vpn.example.com", nil])
            do { _ = try value.makeConfiguration(servers: [nil, nil]); preconditionFailure() } catch {}
            do { _ = try value.makeConfiguration(servers: ["other.example", nil]); preconditionFailure() } catch {}
            let c = try value.makeConfiguration(servers: ["198.51.100.40", nil])
            precondition(c.interface.addresses.map(\.stringRepresentation) == ["10.55.0.2/24"]) // The engine uses no address of its own.
            precondition(c.interface.dns.isEmpty && c.interface.dnsSearch.isEmpty)
            precondition(c.peers.map(\.publicKey.base64Key) == [publicKey, second])
            precondition(c.peers.map { $0.allowedIPs.map(\.stringRepresentation) } == [["0.0.0.0/0", "::/0"], ["10.77.0.0/16"]])
            precondition(c.peers.map { $0.endpoint?.stringRepresentation } == ["198.51.100.40:51820", "198.51.100.30:51821"])
            let b = try start(NEPacketTunnelProvider(), configuration: c); b.stop()
        }
        try scenario("ipv6-ranges-need-an-address") {
            for (address, ranges) in [("10.55.0.2/24", ["10.99.0.0/16"]), ("10.55.0.2/24, FD00:0::2/64", ["10.99.0.0/16", "2001:0DB8::/32"])] {
                let c = try native(config.replacingOccurrences(of: "10.55.0.2/24", with: address)
                    .replacingOccurrences(of: "10.99.0.0/16, 10.88.0.7", with: "10.99.0.0/16, 2001:0DB8::/32")).makeConfiguration(servers: [nil])
                precondition(c.peers[0].allowedIPs.map(\.stringRepresentation) == ranges)
            }
        }
        try scenario("unknown-field-error-redaction") {
            do { _ = try native(config + "\nSENSITIVE_UNKNOWN_FIELD = SENSITIVE_SECRET"); preconditionFailure() }
            catch { precondition(error as? ManagedWireGuardInputError == .unsupportedDirective && !String(reflecting: error).contains("SENSITIVE")) }
        }
        try scenario("swift-c-go-tun-roundtrip") {
            let p = NEPacketTunnelProvider(); let errors = Failures(), traffic = Traffic(); let b = try start(p, failure: errors, traffic: traffic)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet()]); wait { p.packetFlow.packets.count == 1 }
            precondition(p.packetFlow.packets == [packet()]); wait { traffic.values == [64, 64] }; b.stop(); precondition(errors.values.isEmpty)
        }
        try scenario("stop-unblocks-c-read") {
            let p = NEPacketTunnelProvider(); let b = try start(p)
            wait { p.packetFlow.readIsPending }; b.stop(); b.stop()
        }
        try scenario("stale-read-cannot-touch-new-handle") {
            let old = NEPacketTunnelProvider(); let b = try start(old); wait { old.packetFlow.readIsPending }; b.stop()
            let fresh = NEPacketTunnelProvider(); let next = try start(fresh); wait { fresh.packetFlow.readIsPending }
            old.packetFlow.replayOld(packet(99)); fresh.packetFlow.inject([packet(3)])
            wait { fresh.packetFlow.packets.count == 1 }; next.stop()
            precondition(old.packetFlow.packets.isEmpty && fresh.packetFlow.packets == [packet(3)])
        }
        try scenario("revoked-before-start") {
            let live = Flag(); live.revoke()
            do { _ = try start(NEPacketTunnelProvider(), live: live); preconditionFailure() }
            catch { precondition(error as? SplitterPacketFlowError == .stale) }
        }
        try scenario("revoked-after-start") {
            let p = NEPacketTunnelProvider(); let live = Flag(); let errors = Failures(); let b = try start(p, live: live, failure: errors)
            wait { p.packetFlow.readIsPending }; live.revoke(); p.packetFlow.inject([packet()]); wait { !errors.values.isEmpty }; b.stop()
            precondition(errors.values == [.stale] && p.packetFlow.packets.isEmpty)
        }
        try scenario("packets-the-tunnel-cannot-carry-are-dropped") {
            let p = NEPacketTunnelProvider(); let errors = Failures(); let b = try start(p, failure: errors)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([{ var p = packet(1); p[0] = 0x60; return p }()], family: 30)
            var broken = packet(2); broken[3] = 63
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([broken, Data(repeating: 0x45, count: 5), Data(repeating: 0x45, count: 1421)])
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet(3)]); wait { p.packetFlow.packets.count == 1 }; b.stop()
            precondition(p.packetFlow.packets == [packet(3)] && errors.values.isEmpty)
        }
        try scenario("ipv6-is-carried-or-answered") {
            var six = Data(repeating: 1, count: 60); six[0] = 0x60; six[4] = 0; six[5] = 20
            var refused = six; refused[39] = 9; let silent = { (p: Data) -> Data in var p = p; p[39] = 8; return p }(six)
            var answer = six; answer[39] = 7; let reply = answer
            let p = NEPacketTunnelProvider(); let errors = Failures()
            let traffic = Traffic() // Only what the engine took and gave.
            let b = try start(p, failure: errors, traffic: traffic, refuse: { $0.last == 1 && $0[39] == 9 ? reply : $0[39] == 8 ? Data() : nil })
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([refused, silent, six], family: 30); wait { p.packetFlow.packets.count == 2 && traffic.values == [60, 60] }; b.stop()
            precondition(p.packetFlow.packets == [reply, six] && errors.values.isEmpty)
        }
        try scenario("ipv4-can-be-answered-too") {
            let p = NEPacketTunnelProvider(); let errors = Failures(), traffic = Traffic()
            let own = packet(1), silent = packet(2), other = packet(3), reply = packet(4)
            let b = try start(p, failure: errors, traffic: traffic, refuse: { $0 == own ? reply : $0 == silent ? Data() : nil })
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([own, silent, other]); wait { p.packetFlow.packets.count == 2 && traffic.values == [64, 64] }; b.stop()
            precondition(p.packetFlow.packets == [reply, other] && errors.values.isEmpty)
        }
        try scenario("packets-the-system-does-not-take-are-lost") {
            let p = NEPacketTunnelProvider(); p.packetFlow.failWrites(true); let errors = Failures(); let b = try start(p, failure: errors)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet(1)]); wait { p.packetFlow.refusedCount == 1 }
            p.packetFlow.failWrites(false)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet(2)]); wait { p.packetFlow.packets.count == 1 }; b.stop()
            precondition(p.packetFlow.packets == [packet(2)] && errors.values.isEmpty)
        }
        try scenario("duplicate-ne-callback-consumed-once") {
            let p = NEPacketTunnelProvider(); let b = try start(p)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet()], duplicate: true); wait { p.packetFlow.packets.count == 1 && p.packetFlow.readIsPending }; b.stop()
            precondition(p.packetFlow.packets.count == 1)
        }
        try scenario("invalid-mtu-and-scope-blocked") {
            for mtu in [0, 575, 65536, 1400] {
                do { _ = try start(NEPacketTunnelProvider(), mtu: mtu); preconditionFailure() } catch { precondition(error is SplitterPacketFlowError) }
            }
            let c = try native().makeConfiguration(servers: [nil]); c.peers[0].endpoint = Endpoint(from: "vpn.example.com:51820")
            do { _ = try start(NEPacketTunnelProvider(), configuration: c); preconditionFailure() }
            catch { precondition(error as? SplitterPacketFlowError == .invalidConfiguration) }
        }
        try scenario("resolution-failure-does-not-start") {
            let c = try native().makeConfiguration(servers: [nil]); c.interface.listenPort = 65534
            do { _ = try start(NEPacketTunnelProvider(), configuration: c); preconditionFailure() }
            catch { precondition(error as? SplitterPacketFlowError == .invalidConfiguration) }
        }
        try scenario("concurrent-stop-joins-shutdown") {
            let p = NEPacketTunnelProvider(); let b = try start(p); wait { p.packetFlow.readIsPending }
            DispatchQueue.concurrentPerform(iterations: 8) { _ in b.stop() }
            let next = try start(NEPacketTunnelProvider()); next.stop()
        }
        try scenario("owner-deinit-closes-blocked-worker") {
            let p = NEPacketTunnelProvider(); var owner: SplitterPacketFlowBackend? = try start(p)
            wait { p.packetFlow.readIsPending }; precondition(owner != nil); owner = nil
            let next = try start(NEPacketTunnelProvider()); next.stop()
        }
        try scenario("bounded-batch-backpressure") {
            let p = NEPacketTunnelProvider(); let b = try start(p); wait { p.packetFlow.readIsPending }
            let packets = (0..<300).map { packet(UInt8($0 & 255)) }; p.packetFlow.inject(packets)
            wait { p.packetFlow.packets.count == 300 }; b.stop(); precondition(p.packetFlow.packets == packets)
        }
        try scenario("old-callback-cannot-consume-next-read") {
            let p = NEPacketTunnelProvider(), traffic = Traffic()
            let b = try start(p, traffic: traffic)
            wait { p.packetFlow.readIsPending }; p.packetFlow.inject([packet(1)])
            wait { p.packetFlow.readIsPending && traffic.values == [64, 64] }
            p.packetFlow.replayOld(packet(99))
            p.packetFlow.inject([packet(2)])
            wait { traffic.values == [128, 128] }; b.stop()
            precondition(p.packetFlow.packets == [packet(1), packet(2)])
        }
        try scenario("mixed-sizes-and-drops-keep-order") {
            let p = NEPacketTunnelProvider(), traffic = Traffic()
            let b = try start(p, traffic: traffic)
            let packets = (0..<160).map { index -> Data in
                let size = [20, 1420, 83, 51, 576, 844, 513, 71][index % 8]
                var data = Data(repeating: UInt8(index), count: size)
                data[0] = 0x45; data[2] = UInt8(size >> 8); data[3] = UInt8(size & 255)
                return data
            }
            let bytes = packets.reduce(0) { $0 + $1.count }
            var bad = packet(); bad[3] = 63
            wait { p.packetFlow.readIsPending }
            p.packetFlow.inject(packets.flatMap { [$0, bad] })
            wait { traffic.values == [bytes, bytes] }; b.stop()
            precondition(p.packetFlow.packets == packets)
        }
        try scenario("revoke-on-first-delivery-stops-the-burst") {
            let p = NEPacketTunnelProvider(), live = Flag(), errors = Failures()
            let b = try SplitterPacketFlowBackend.start(provider: p, configuration: native().makeConfiguration(servers: [nil]),
                mtu: 1420, isCurrent: { live.value }, refuse: { _ in nil },
                count: { _, received in if received > 0 { live.revoke() } }, failure: { errors.add($0) })
            wait { p.packetFlow.readIsPending }
            p.packetFlow.inject((0..<128).map { packet(UInt8($0)) })
            wait { !errors.values.isEmpty }; b.stop()
            precondition(errors.values == [.stale] && p.packetFlow.packets == [packet(0)])
        }
        try scenario("rejected-writes-do-not-consume-the-rest-of-a-read") {
            let p = NEPacketTunnelProvider(), errors = Failures(), traffic = Traffic()
            let flow = p.packetFlow
            flow.failWrites(true)
            let b = try SplitterPacketFlowBackend.start(provider: p, configuration: native().makeConfiguration(servers: [nil]),
                mtu: 1420, isCurrent: { true }, refuse: { _ in nil },
                count: { sent, received in
                    traffic.add(sent, received)
                    if received > 0 && traffic.values[1] == 128 { flow.failWrites(false) }
                }, failure: { errors.add($0) })
            let four = (0..<16).map { packet(UInt8($0)) }
            let six = (0..<7).map { index in
                var value = packet(UInt8(index + 16))
                value[0] = 0x60; value[4] = 0; value[5] = 24
                return value
            }
            wait { flow.readIsPending }; flow.inject(four)
            wait { flow.readIsPending }; flow.inject(six, family: AF_INET6)
            wait { traffic.values == [23 * 64, 23 * 64] }
            b.stop()
            precondition(flow.refusedCount == 2 && errors.values.isEmpty)
            precondition(flow.packets == Array(four.dropFirst(2)) + six)
        }
        try scenario("batch-abi-rejects-invalid-bounds-and-stopped-handle") {
            let handle = wgTurnOnPacketFlow("fixture", 1420)
            precondition(handle >= 0)
            var out = [UInt8](repeating: 0, count: 1420), sizes = [UInt16](repeating: 0, count: 9)
            precondition(wgReadPacketFlowBatch(handle, &out, 1419, &sizes, 1) == -1)
            precondition(wgReadPacketFlowBatch(handle, &out, 1420, &sizes, 0) == -1)
            precondition(wgReadPacketFlowBatch(handle, &out, 1420, &sizes, 9) == -1)
            precondition(wgReadPacketFlowBatch(handle, &out, 1420, nil, 1) == -1)
            wgTurnOffPacketFlow(handle)
            precondition(wgReadPacketFlowBatch(handle, &out, 1420, &sizes, 8) == -1)
        }
        try scenario("inline-reads-do-not-recurse") {
            let p = NEPacketTunnelProvider(), traffic = Traffic()
            let packets = (0..<2048).map { packet(UInt8(truncatingIfNeeded: $0)) }
            p.packetFlow.preload(packets)
            let b = try start(p, traffic: traffic)
            let bytes = packets.count * 64
            wait { p.packetFlow.readIsPending && traffic.values == [bytes, bytes] }
            b.stop()
            precondition(p.packetFlow.packets == packets)
        }
        try scenario("local-answer-does-not-repeat-admission") {
            let p = NEPacketTunnelProvider(), traffic = Traffic(), visits = Traffic()
            let answer = packet(255)
            let b = try start(p, traffic: traffic, refuse: { data in
                visits.add(1, 0)
                return data[20] == 10 ? answer : data[20] == 19 ? Data() : nil
            })
            let packets = (0..<32).map { packet(UInt8($0)) }
            wait { p.packetFlow.readIsPending }
            p.packetFlow.inject(packets, duplicate: true)
            wait { p.packetFlow.readIsPending && traffic.values == [30 * 64, 30 * 64] }
            b.stop()
            precondition(visits.values == [32, 0])
            precondition(p.packetFlow.packets.count == 31)
            precondition(p.packetFlow.packets.filter { $0 != answer } == packets.filter { $0[20] != 10 && $0[20] != 19 })
        }
        try scenario("revoke-during-input-admission") {
            let p = NEPacketTunnelProvider(), live = Flag(), errors = Failures(), traffic = Traffic()
            let b = try start(p, live: live, failure: errors, traffic: traffic, refuse: { data in
                if data[20] == 7 { live.revoke() }
                return nil
            })
            wait { p.packetFlow.readIsPending }
            p.packetFlow.inject((0..<8).map { packet(UInt8($0)) })
            wait { errors.values == [.stale] }; b.stop()
            precondition(traffic.values == [0, 0] && p.packetFlow.packets.isEmpty)
        }
        try scenario("input-vector-bounds-full-and-closed") {
            let handle = wgTurnOnPacketFlow("fixture", 1420)
            precondition(handle >= 0)
            packet().withUnsafeBytes { raw in
                let view = iovec(iov_base: UnsafeMutableRawPointer(mutating: raw.baseAddress), iov_len: raw.count)
                var vector = [iovec](repeating: view, count: 9)
                precondition(wgTryWritePacketFlowBatch(handle, nil, 1) == -1)
                precondition(wgTryWritePacketFlowBatch(handle, &vector, 0) == -1)
                precondition(wgTryWritePacketFlowBatch(handle, &vector, 9) == -1)
                for bad in [19, 1421, Int.max] {
                    vector[1].iov_len = bad
                    precondition(wgTryWritePacketFlowBatch(handle, &vector, 2) == -1)
                }
                vector[1] = iovec(iov_base: nil, iov_len: raw.count)
                precondition(wgTryWritePacketFlowBatch(handle, &vector, 2) == -1)
                vector[1] = view
                wait { wgTryWritePacketFlowBatch(handle, &vector, 8) == 8 * 64 }
                // With no output reader: 32 echoed, one echo blocked, 32 queued.
                for _ in 8..<65 {
                    precondition(wgWritePacketFlow(handle, raw.bindMemory(to: UInt8.self).baseAddress, 64) == 64)
                }
                precondition(wgTryWritePacketFlowBatch(handle, &vector, 1) == -2)
                wgTurnOffPacketFlow(handle)
                precondition(wgTryWritePacketFlowBatch(handle, &vector, 1) == -1)
            }
        }
        precondition(scenarios == 30)
        print("packet-flow-harness=PASS scenarios=30 queue_tun_cabi=ACTUAL upstream_parser=ACTUAL admission=ACTUAL framework_models_engine=TEST_DOUBLES network=NOT_APPLIED")
    }
}
