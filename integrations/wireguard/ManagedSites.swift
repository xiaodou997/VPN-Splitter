// SPDX-License-Identifier: MIT
import Foundation
@preconcurrency import NetworkExtension
import PolicyCore
import ProviderConfiguration

/// The websites of a list inside one run of either protocol: asks for their addresses at once
/// and then every minute, and says when there may be something new. What becomes of an
/// address is decided by the plan that uses the answers.
@MainActor
final class ManagedSites {
    private(set) var answers = ManagedSiteAnswers()
    private let names: [String]
    private weak var provider: NEPacketTunnelProvider?
    private let own: OwnQuestions
    private let changed: () -> Void
    private var asked: [PolicyCore.IPv4Address]?
    private var task: Task<Void, Never>?
    /// The first answers are there, or nobody waits for them any more.
    private var told = false

    init(_ names: [String], _ provider: NEPacketTunnelProvider, own: OwnQuestions, changed: @escaping () -> Void) {
        self.names = names; self.provider = provider; self.own = own; self.changed = changed
    }

    /// `resolvers` are the VPN's and are asked through the tunnel. None: the system's own.
    /// `again`: also when they are the same, after a new network or a new session.
    func ask(_ resolvers: [PolicyCore.IPv4Address], again: Bool = false) {
        guard !names.isEmpty, again || asked != resolvers else { return }
        asked = resolvers
        task?.cancel()
        task = Task { @MainActor [weak self] in
            for round in 0... {
                guard let complete = await self?.round(resolvers), !Task.isCancelled else { return }
                do { try await Task.sleep(for: ManagedSiteLookup.pause(round, complete: complete)) } catch { return }
            }
        }
    }
    func stop() { task?.cancel(); task = nil; told = true }

    /// Waits for the first answers, for a start that has nothing else to route.
    func settle() async {
        for _ in 0..<120 where !told && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Every name once. A slow one does not hold back the others for longer than two seconds,
    /// and the system settings change at most twice. True when nothing about any of them is open.
    private func round(_ resolvers: [PolicyCore.IPv4Address]) async -> Bool {
        guard let provider else { return false }
        let lookup = ManagedSiteLookup(provider, resolvers, own: own), names = names
        return await withTaskGroup(of: (String, ManagedSiteLookup.Answer)?.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            var waiting = names.makeIterator(), open = names.count, complete = true
            for name in (0..<8).compactMap({ _ in waiting.next() }) { group.addTask { (name, await lookup.addresses(name)) } }
            for await result in group {
                guard !Task.isCancelled else { break }
                if let (name, found) = result {
                    answers.record(name, found.addresses, at: ProcessInfo.processInfo.systemUptime)
                    if !found.complete { complete = false }
                    open -= 1
                    if let next = waiting.next() { group.addTask { (next, await lookup.addresses(next)) } }
                } else if names.contains(where: answers.knows) { tell() }
                if open == 0 { break }
            }
            group.cancelAll()
            if !Task.isCancelled { tell() }
            return complete
        }
    }
    private func tell() { told = true; changed() }
}
