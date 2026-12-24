// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import ExternalFlowWire
import ExternalCore
import PolicyCore

/// One per verified session. Only a direct grant reaches this queue. An
/// acknowledgement is valid for exactly the last issued, ordered batch.
final class ApplicationRouteQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt32] = []
    private var issued: [UInt32] = []
    private var approved: Set<UInt32> = []
    private var closed = false

    func stop() { lock.withLock { closed = true } }

    func advance(granted: [UInt32]) throws -> [UInt32] {
        try lock.withLock {
            guard !closed, granted == issued else { throw ApplicationFlowError.wrongOrder }
            approved.formUnion(granted)
            issued = Array(pending.prefix(8))
            pending.removeFirst(issued.count)
            return issued
        }
    }

    func submit(_ address: UInt32) throws -> Bool {
        try lock.withLock {
            guard !closed else { throw ApplicationFlowError.expired }
            if approved.contains(address) { return true }
            if !issued.contains(address), !pending.contains(address) {
                guard pending.count + approved.count + issued.count < 48 else {
                    closed = true
                    throw ApplicationFlowError.unavailable
                }
                pending.append(address)
            }
            return false
        }
    }

    func require(_ endpoint: NWEndpoint) async throws {
        guard case .hostPort(.ipv4(let ip), let port) = endpoint, port.rawValue != 53, port.rawValue != 0 else {
            throw ApplicationFlowError.invalid
        }
        let raw = ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let address = PolicyCore.IPv4Address(rawValue: raw)
        // No privilege request for local destinations. Non-routable and
        // fake-IP destinations must never acquire a public route.
        guard !ExternalPlanner.isUnroutableForDirect(address) else { throw ApplicationFlowError.unavailable }
        guard ExternalPlanner.publicApplicationHost(address) else { return }
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try submit(raw) { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ApplicationFlowError.unavailable
    }
}
#endif
