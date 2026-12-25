// SPDX-License-Identifier: MIT
import Foundation
@preconcurrency import NetworkExtension
import ProviderConfiguration
import ProviderSession

/// A run of either protocol, as the provider's entry points see it.
@MainActor
protocol ManagedTunnelSession: AnyObject {
    /// The most specific reason seen, for the error the system hands to the app.
    var reason: ManagedRunFailure? { get }
    func start(completion: @escaping ProviderSessionController.Completion)
    func stop(completion: @escaping ProviderSessionController.Completion)
    func woke()
}

/// Retains pending native callbacks, and blocks a replacement while the end is uncertain.
@MainActor
enum ManagedSessionSlot {
    private static var retained: (any ManagedTunnelSession)?
    static func take<Session: ManagedTunnelSession>(_ make: () throws -> Session) throws -> Session {
        guard retained == nil else { throw ManagedRunFailure.unavailable }
        let session = try make()
        retained = session
        return session
    }
    static func release(_ session: any ManagedTunnelSession) { if retained === session { retained = nil } }
}

/// One live run bound to the authenticated connection of the app that asked for it.
final class FlowEpoch: @unchecked Sendable {
    let identity: ProviderSessionIdentity
    let authorization: ManagedRunAuthorization
    private let lock = NSLock()
    private var valid = true
    @MainActor
    init(_ received: ManagedReceivedConfiguration, provider: NEPacketTunnelProvider, scope: ManagedTrafficScope) throws {
        guard received.purpose == .run, let authorization = received.authorization, authorization.isCurrent() else {
            throw ManagedRunFailure.unavailable
        }
        // The system, not the app, says whether it separates programs or addresses here.
        guard provider.routingMethod == (scope == .applications ? .sourceApplication : .destinationIP) else {
            throw ManagedRunFailure.routing
        }
        let p = received.request.profile
        identity = ProviderSessionIdentity(provider: UUID(), session: received.request.attemptID,
            profile: p.profileID, credential: p.credentialID, ownershipNonce: p.policyRevision,
            generation: p.generation, networkEpoch: 1)
        self.authorization = authorization
    }
    func current() -> ProviderSessionIdentity? {
        lock.lock(); let permitted = valid; lock.unlock()
        return permitted && authorization.isCurrent() ? identity : nil
    }
    func invalidate() { lock.lock(); valid = false; lock.unlock(); authorization.invalidate() }
}
