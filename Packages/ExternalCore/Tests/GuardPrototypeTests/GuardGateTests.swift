// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import XCTest
@testable import GuardPrototype

final class GuardGateTests: XCTestCase {
    let generation = UUID()
    let now: UInt64 = 4_000_000_000
    func config() throws -> GuardConfiguration {
        var plan = SplitList(rules: [.init(target: "203.0.113.0/24", routing: .init(.vpn))])
        try plan.setLocked(true, ruleID: plan.rules[0].id, way: .except)
        let snapshot = try DisconnectedFilter.compile(plan, way: .except, masterEnabled: true)
        return try GuardConfiguration(generation: generation, owner: 501, snapshot: snapshot)
    }
    func lease(_ sequence: UInt64 = 1, _ interface: String? = "utun3") -> GuardLease {
        GuardLease(generation: generation, sequence: sequence, sent: now, interface: interface, index: interface == nil ? 0 : 11)
    }
    func testTwoCallbacksAndFreshOwnerRequired() throws {
        var state = GuardGate.State()
        let config = try config()
        try state.install(config, socket: true, instance: UUID())
        XCTAssertFalse(state.renew(lease(), uid: 501, now: now))
        try state.install(config, socket: false, instance: UUID())
        XCTAssertFalse(state.renew(lease(), uid: 502, now: now))
        XCTAssertFalse(state.renew(lease(1, "en0"), uid: 501, now: now))
        XCTAssertFalse(state.renew(lease(), uid: 501, now: now - 1))
        XCTAssertFalse(state.renew(lease(), uid: 501, now: now + 3_000_000_000))
        XCTAssertTrue(state.renew(lease(), uid: 501, now: now))
        XCTAssertFalse(state.renew(lease(), uid: 501, now: now))
        let packet = GuardPacket.Frame.ip(0xcb007109, 9)
        XCTAssertFalse(state.permits(packet, interface: "en0", index: 11, now: now))
        XCTAssertFalse(state.permits(packet, interface: "utun3", index: 12, now: now))
        XCTAssertTrue(state.permits(packet, interface: "utun3", index: 11, now: now))
        XCTAssertFalse(state.permits(packet, interface: "utun3", index: 11, now: now + 3_000_000_000))
        XCTAssertTrue(state.renew(lease(2, nil), uid: 501, now: now))
        XCTAssertFalse(state.permits(packet, interface: "utun3", index: 11, now: now))
        XCTAssertTrue(state.permits(.ip(0xcb007209, 9), interface: "en0", index: 5, now: now))
    }

    func testExistingSocketDoesNotMoveToPhysicalInterface() throws {
        var state = GuardGate.State()
        let config = try config()
        try state.install(config, socket: true, instance: UUID())
        try state.install(config, socket: false, instance: UUID())
        XCTAssertTrue(state.renew(lease(), uid: 501, now: now))
        for proto: Int32 in [6, 17] {
            let key = try XCTUnwrap(GuardPacket.portKey(proto, 4545))
            state.ports.insert(key)
            let packet = GuardPacket.Frame.ip(0xc0000209, key)
            XCTAssertTrue(state.permits(packet, interface: "utun3", index: 11, now: now))
            XCTAssertFalse(state.permits(packet, interface: "en0", index: 4, now: now))
            XCTAssertFalse(state.permits(.ip(nil, key), interface: "en0", index: 4, now: now))
            XCTAssertFalse(state.permits(.ip(0xc0000209, nil), interface: "en0", index: 4, now: now))
        }
        try state.install(config, socket: true, instance: UUID())
        XCTAssertNil(state.lease)
        XCTAssertFalse(state.renew(lease(), uid: 501, now: now))
    }

    func testHeaderBoundsAndFragments() throws {
        let bytes: [UInt8] = [0x45,0,0,28,0,0,0,0,64,17,0,0,192,0,2,1,203,0,113,9,0x12,0x34,0,53,0,8,0,0]
        for link in [[], [UInt8](repeating: 0, count: 12) + [8,0], [UInt8](repeating: 0, count: 12) + [129,0,0,0,8,0]] {
            let packet = link + bytes
            for size in 0..<packet.count {
                let frame = Array(packet.prefix(size)).withUnsafeBytes { GuardPacket.parse($0, ethernet: !link.isEmpty) }
                guard case .invalid = frame else { return XCTFail("truncated packet") }
            }
            let frame = packet.withUnsafeBytes { GuardPacket.parse($0, ethernet: !link.isEmpty) }
            guard case .ip(0xcb007109, let key) = frame else { return XCTFail("destination") }
            XCTAssertEqual(key, GuardPacket.portKey(17, 0x1234))
        }
        var fragment = bytes
        fragment[6] = 32
        guard case .ip(_, nil) = fragment.withUnsafeBytes({ GuardPacket.parse($0, ethernet: false) }) else {
            return XCTFail("fragment")
        }
    }

    func testAmbiguousAppExceptionAndSnapshotPrivacy() throws {
        let app = ExternalSavedRule(kind: .application, target: "Private", applicationIdentifier: "org.example.private")
        let ip = ExternalSavedRule(target: "203.0.113.0/24", routing: .init(.vpn))
        var plan = SplitList(rules: [app, ip])
        try plan.setLocked(true, ruleID: ip.id, way: .except)
        let family = DisconnectedFilter.Identity(identifier: "org.example.private", codeHash: Data(repeating: 4, count: 20))
        let data = try DisconnectedFilter.compile(plan, way: .except, masterEnabled: true, verifiedFamilies: [app.id: [family]])
        let string = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(string.contains(family.identifier))
        XCTAssertFalse(string.contains(family.codeHash.base64EncodedString()))
        XCTAssertThrowsError(try GuardConfiguration(generation: generation, owner: 501, snapshot: data))
    }
}
#endif
