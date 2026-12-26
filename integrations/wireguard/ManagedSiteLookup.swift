// SPDX-License-Identifier: MIT
import Foundation
import Network
@preconcurrency import NetworkExtension
import PolicyCore
import ProviderConfiguration

/// Finds the addresses of a website where the programs of this Mac find them too: at the
/// VPN's resolvers when the connection uses them for this name, otherwise at the system's.
/// Names and addresses are neither logged nor kept here.
struct ManagedSiteLookup: Sendable {
    private let resolvers: [String]
    private let interface: NWInterface?
    private let port: NWEndpoint.Port

    @MainActor
    init(_ provider: NEPacketTunnelProvider, _ resolvers: [PolicyCore.IPv4Address]) {
        self.init(resolvers: resolvers.map(\.description), interface: resolvers.isEmpty ? nil : provider.virtualInterface)
    }
    init(resolvers: [String], interface: NWInterface?, port: NWEndpoint.Port = 53) {
        self.resolvers = resolvers; self.interface = interface; self.port = port
    }

    /// Until the next round: soon while a name has no address, then every minute.
    static func pause(_ round: Int, complete: Bool) -> Duration {
        .seconds(complete ? NameAnswerLimits.interval : min(NameAnswerLimits.interval, 3 * Double(1 << min(round, 5))))
    }

    struct Answer: Sendable {
        var addresses = ManagedSiteAddresses()
        /// An address is known, and nobody still owes an answer about the other family.
        var complete = false
    }
    func addresses(_ name: String) async -> Answer {
        guard !resolvers.isEmpty else {
            let found = await ManagedServerNames.all(name)
            let addresses = ManagedSiteAddresses(ipv4: Set(found.compactMap { try? PolicyCore.IPv4Address($0) }),
                                                 ipv6: Set(found.compactMap { try? PolicyCore.IPv6Address($0) }))
            return .init(addresses: addresses, complete: !addresses.isEmpty)
        }
        // Without the interface the question would leave on the open network.
        guard let interface else { return .init() }
        async let first = ask(name, .ipv4, interface), second = ask(name, .ipv6, interface)
        let (ipv4, ipv6) = await (first, second)
        let addresses = ManagedSiteAddresses(ipv4: ipv4?.ipv4 ?? [], ipv6: ipv6?.ipv6 ?? [])
        return .init(addresses: addresses, complete: ipv4 != nil && ipv6 != nil && !addresses.isEmpty)
    }
    /// Nil when no resolver had an answer.
    private func ask(_ name: String, _ family: ManagedDNSMessage.Family, _ interface: NWInterface) async -> ManagedSiteAddresses? {
        for _ in 0..<2 {
            for resolver in resolvers.prefix(2) {
                guard !Task.isCancelled else { return nil }
                if case .addresses(let found) = await Question(name, family, resolver, port, interface).reply() { return found }
            }
        }
        return nil
    }

    /// One datagram and its reply. Everything happens on the queue.
    private final class Question: @unchecked Sendable {
        private let name: String
        private let family: ManagedDNSMessage.Family
        private let id = UInt16.random(in: .min ... .max)
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "vpnsplitter.site-lookup")
        private var done: CheckedContinuation<ManagedDNSMessage.Reply?, Never>?

        init(_ name: String, _ family: ManagedDNSMessage.Family, _ resolver: String, _ port: NWEndpoint.Port, _ interface: NWInterface) {
            self.name = name; self.family = family
            let parameters = NWParameters.udp
            parameters.requiredInterface = interface
            connection = NWConnection(host: NWEndpoint.Host(resolver), port: port, using: parameters)
        }
        /// Nil when nothing came back in time.
        func reply() async -> ManagedDNSMessage.Reply? {
            await withCheckedContinuation { done in
                queue.async { [self] in
                    self.done = done
                    connection.stateUpdateHandler = { [weak self] in if case .failed = $0 { self?.finish(nil) } }
                    connection.start(queue: queue)
                    connection.send(content: ManagedDNSMessage.question(name, family, id: id), completion: .contentProcessed { [weak self] error in
                        if error != nil { self?.finish(nil) }
                    })
                    receive()
                    queue.asyncAfter(deadline: .now() + 1.5) { self.finish(nil) }
                }
            }
        }
        private func receive() {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, self.done != nil else { return }
                guard error == nil, let data else { self.finish(nil); return }
                let reply = ManagedDNSMessage.reply(data, to: self.name, self.family, id: self.id)
                if reply == .unrelated { self.receive() } else { self.finish(reply) }
            }
        }
        private func finish(_ reply: ManagedDNSMessage.Reply?) {
            guard let done else { return }
            self.done = nil
            connection.cancel()
            done.resume(returning: reply)
        }
    }
}
