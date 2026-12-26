// SPDX-License-Identifier: MIT
// TEST DOUBLE of the engine: records the calls, and says what the scenario wants.
import Foundation
import NetworkExtension
import ProviderConfiguration

final class OpenVPNEngine: @unchecked Sendable {
    nonisolated(unsafe) static var latest: OpenVPNEngine!
    let count: @Sendable (Int, Int) -> Void
    /// Whether a packet of this Mac is answered by the extension.
    let takes: @Sendable (Data) -> Bool
    private let signal: @Sendable (Int, OpenVPNSignal) -> Void
    private let lock = NSLock()
    private var number = 0
    private var epoch: UInt64 = 0
    var run: Int { lock.lock(); defer { lock.unlock() }; return number }

    init(provider: NEPacketTunnelProvider, takes: @escaping @Sendable (Data) -> Bool, count: @escaping @Sendable (Int, Int) -> Void, signal: @escaping @Sendable (Int, OpenVPNSignal) -> Void) {
        self.count = count; self.takes = takes; self.signal = signal; Self.latest = self
    }
    func start(_ number: Int, _ request: OpenVPNRequest) {
        lock.lock(); self.number = number; lock.unlock()
        let servers = request.profile.split(separator: "\n").filter { $0.hasPrefix("remote ") }.map { $0.split(separator: " ")[1] }
        Trace.shared.record("engineStart " + servers.joined(separator: ","))
    }
    func open(_ epoch: UInt64, _ gate: ManagedIPv6Gate) {
        Trace.shared.record("engineOpen \(epoch)"); Trace.shared.record("ranges " + gate.ranges.map(\.description).joined(separator: ","))
    }
    func reconnect() { Trace.shared.record("engineReconnect") }
    func pause() { Trace.shared.record("enginePause") }
    func stop(_ done: @escaping @Sendable () -> Void) { Trace.shared.record("engineStop"); DispatchQueue.global().async(execute: done) }

    /// Like the real core: never on the main thread, and one word after the other.
    private static let voice = DispatchQueue(label: "engine-double")
    func say(_ value: OpenVPNSignal, run: Int? = nil) {
        let number = run ?? self.run
        Self.voice.async { [signal] in signal(number, value) }
    }
    func assign(_ address: String = "10.77.0.2", server: String = "203.0.113.9", mtu: Int = 0, dns: [String] = [], address6: String? = nil, routes6: [String] = [], run: Int? = nil) {
        lock.lock(); epoch += 1; let next = epoch; lock.unlock()
        say(.assigned(next, .init(address: address, prefix: 24, server: server, mtu: mtu, dns: dns, routes: 2, defaultRoute: true, address6: address6, routes6: routes6)), run: run)
    }
}
