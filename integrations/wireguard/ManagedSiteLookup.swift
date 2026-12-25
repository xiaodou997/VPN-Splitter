// SPDX-License-Identifier: MIT
import Foundation
import Network
@preconcurrency import NetworkExtension
import PolicyCore
import ProviderConfiguration

/// Finds the IPv4 addresses of a website where the programs of this Mac find them too: at the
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
        .seconds(complete ? NameAnswers.interval : min(NameAnswers.interval, 3 * Double(1 << min(round, 5))))
    }

    func addresses(_ name: String) async -> Set<PolicyCore.IPv4Address> {
        guard !resolvers.isEmpty else { return Set(await ManagedServerNames.all(name).compactMap { try? PolicyCore.IPv4Address($0) }) }
        // Without the interface the question would leave on the open network.
        guard let interface else { return [] }
        for _ in 0..<2 {
            for resolver in resolvers.prefix(2) {
                guard !Task.isCancelled else { return [] }
                if case .addresses(let found) = await Question(name, resolver, port, interface).reply() { return found }
            }
        }
        return []
    }

    /// One datagram and its reply. Everything happens on the queue.
    private final class Question: @unchecked Sendable {
        private let name: String
        private let id = UInt16.random(in: .min ... .max)
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "vpnsplitter.site-lookup")
        private var done: CheckedContinuation<ManagedDNSMessage.Reply?, Never>?

        init(_ name: String, _ resolver: String, _ port: NWEndpoint.Port, _ interface: NWInterface) {
            self.name = name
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
                    connection.send(content: ManagedDNSMessage.question(name, id: id), completion: .contentProcessed { [weak self] error in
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
                let reply = ManagedDNSMessage.reply(data, to: self.name, id: self.id)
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
