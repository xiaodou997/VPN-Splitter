// SPDX-License-Identifier: MIT
import Foundation
@preconcurrency import NetworkExtension
import ManagedSettings
import PolicyCore
import ProviderConfiguration

/// Looks at every packet that enters the tunnel, on the queue of the engine, and keeps the
/// questions that are answered here. Everything else goes on untouched.
final class ManagedNameTap: @unchecked Sendable {
    private let lock = NSLock()
    private let wildcards: [String]
    private let own: OwnQuestions
    private let answer: @Sendable (TunnelNameQuery, _ mtu: Int) -> Void
    private var servers: [PolicyCore.IPv4Address] = []
    private var mtu = 0
    /// The server exists only here, so nothing for it may go on.
    private var here = false

    fileprivate init(_ wildcards: [String], _ own: OwnQuestions, answer: @escaping @Sendable (TunnelNameQuery, Int) -> Void) {
        self.wildcards = wildcards; self.own = own; self.answer = answer
    }
    /// Empty `resolvers`: this program is the server.
    fileprivate func use(_ resolvers: [PolicyCore.IPv4Address], mtu: Int) {
        lock.withLock { here = resolvers.isEmpty; servers = here ? [TunnelNameServer.address] : resolvers; self.mtu = mtu }
    }
    /// True when the packet ends here.
    func takes(_ packet: Data) -> Bool {
        guard !wildcards.isEmpty, packet.count >= 20 else { return false }
        let (servers, mtu, here) = lock.withLock { (self.servers, self.mtu, self.here) }
        if here {
            // Only the local resolver's address is ours. Check the IPv4
            // destination before attempting DNS parsing, even for non-UDP.
            let destination = packet.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) }
            guard destination == TunnelNameServer.address.rawValue.bigEndian else { return false }
        }
        guard let question = TunnelNameQuery(packet, servers: servers) else { return here }
        if !here {
            // Mail servers and the like go to the VPN's resolver as usual, and so does what this program asks it.
            guard question.query.kind != .other, Wildcard.base(of: question.query.name, in: wildcards) != nil, !own.contains(question.query) else { return false }
        }
        answer(question, mtu)
        return true
    }
}

/// The names below the wildcards of a list inside one run of either protocol (ADR-RULE-WILD-01).
@MainActor
final class ManagedNames {
    let own = OwnQuestions()
    private(set) var tap: ManagedNameTap!
    private(set) var answers = ManagedWildcardAnswers()
    private let wildcards: [String]
    private weak var provider: NEPacketTunnelProvider?
    /// Makes the system use what `answers` has now, and returns when it does.
    private let apply: @MainActor () async -> Void
    private var desk: NameDesk!
    private var filter: ManagedTrafficRules.Filter?
    private let lookup = Lookup()

    private final class Lookup: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ManagedSiteLookup?
        var current: ManagedSiteLookup? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    init(_ wildcards: [String], _ provider: NEPacketTunnelProvider, apply: @escaping @MainActor () async -> Void) {
        self.wildcards = wildcards; self.provider = provider; self.apply = apply
        desk = NameDesk(wildcards, ask: { [lookup] in await lookup.current?.answer($0) ?? .init() },
                        forward: { [lookup] in await lookup.current?.forward($0) },
                        arrange: { [weak self] in await self?.arrange($0, $1) ?? $1 })
        tap = ManagedNameTap(wildcards, own) { [weak self] question, mtu in
            Task { @MainActor [weak self] in
                guard let desk = self?.desk else { return }
                let packet = question.packet(await desk.reply(to: question.query), mtu: mtu)
                guard let self, self.lookup.current != nil else { return }
                _ = self.provider?.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: AF_INET)])
            }
        }
    }
    /// The system works with these settings now.
    func use(_ resolvers: [PolicyCore.IPv4Address], _ filter: ManagedTrafficRules.Filter, mtu: Int) {
        guard !wildcards.isEmpty, let provider else { return }
        self.filter = filter
        lookup.current = ManagedSiteLookup(provider, resolvers, own: own)
        tap.use(resolvers, mtu: mtu)
    }
    func stop() { lookup.current = nil }

    private func arrange(_ name: String, _ found: ManagedSiteAddresses) async -> ManagedSiteAddresses {
        guard let filter else { return found }
        let before = answers
        let given = answers.give(name, found, filter, wildcards: wildcards, at: ProcessInfo.processInfo.systemUptime)
        if !before.holds(name, given) || before.blocked != answers.blocked { await apply() }
        return given
    }
}
