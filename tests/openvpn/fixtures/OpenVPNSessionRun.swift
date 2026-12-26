// SPDX-License-Identifier: MIT
// One run through the real delivery, planning and session code. The system is a double.
import AppCore
import Foundation
import NetworkExtension
@testable import ProviderConfiguration
import ProviderSession

@MainActor
final class Run {
    let provider = NEPacketTunnelProvider(), broker = ManagedDeliveryBroker(), connection = UUID()
    let session: ManagedOpenVPNSession
    let authorization: ManagedRunAuthorization?
    var result: Result<Void, ProviderSessionFailure>?

    init(_ profile: Data, username: String = "tester", password: String = "synthetic", rules: String = "10.77.0.0/24",
         scope: ManagedTrafficScope = .listed, separates: NETunnelProviderRoutingMethod = .destinationIP) throws {
        provider.routingMethod = separates
        let file = try ManagedOpenVPNFile(profile: OpenVPNImport.read(profile).profile!, username: username, password: password)
        let material = try ManagedCredentialMaterial(configuration: file.encoded(), policyArchive: ManagedWireGuardInput.encodePolicy(rules, scope: scope))
        let descriptor = try ManagedProfileDescriptor(profileID: UUID(), credentialID: UUID(), policyRevision: UUID(), generation: 1, kind: .openVPN)
        let reference = ManagedPrivateRecord.reference("synthetic")
        let handle = try ManagedCredentialHandle(profile: descriptor, ownerUID: 501, persistentReference: reference)
        let grant = ManagedDeliveryAuthorization(id: UUID(), handle: handle, request: .init(profile: descriptor))
        let challenge = try broker.open(connection: connection, kernelUID: 501)
        try broker.stage(ManagedDeliveryEnvelope(challenge: challenge, grant: grant, material: material, purpose: .run)
            .encodedForAuthenticatedXPC(), connection: connection)
        let launch = try ManagedLaunchContract.check(providerBundleIdentifier: "p", expectedProviderBundleIdentifier: "p",
            providerConfiguration: ManagedLaunchContract.providerConfiguration(for: descriptor, reference: reference), passwordReference: nil,
            options: ManagedLaunchContract.startOptions(for: grant.request))
        let received = try broker.consume(launch, ownerUID: 501)
        authorization = received.authorization
        guard case .openVPN(let input) = try received.material.withContents({
            try CheckedManagedInput.prepare(received.request.profile.kind, configuration: $0, policyArchive: $1)
        }) else { fatalError("protocol") }
        session = try ManagedOpenVPNSession.make(provider: provider, input: input, received: received, event: { Trace.shared.record($0) })
        session.start { self.result = $0 }
    }
    func connected() async {
        await wait { result != nil }
        guard case .success = result else { fatalError("\(result!) \(String(describing: session.reason)) \(Trace.shared.read())") }
    }
    func stop() { session.stop { _ in } }
}
@MainActor func wait(_ seconds: Double = 5, _ test: () -> Bool) async {
    for _ in 0..<Int(seconds * 200) {
        if test() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    fatalError("harness timed out: \(Trace.shared.read())")
}
func count(_ prefix: String) -> Int { Trace.shared.read().filter { $0.hasPrefix(prefix) }.count }
func index(_ prefix: String) -> Int { Trace.shared.read().firstIndex { $0.hasPrefix(prefix) }! }
func applied6() -> String { String(Trace.shared.read().last { $0.hasPrefix("six ") }!.dropFirst(4)) }
func applied() -> String { String(Trace.shared.read().last { $0.hasPrefix("apply") }!.dropFirst(6)) }
