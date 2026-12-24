// SPDX-License-Identifier: MIT
import Foundation
import XCTest
import ExternalCore
import PolicyCore
@testable import ExternalExecution
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func snapshot(rows: Set<ExternalRoute>? = nil, dns: String = "10.8.0.53", gateway: String = "192.0.2.1",
                      capturedAt: TimeInterval = 100) throws -> ExternalObservation {
    let routes = try rows ?? Set([
        ExternalRoute(destination: IPv4CIDR("0.0.0.0/0"), gateway: gateway, interface: "en7", flags: "UGSc"),
        ExternalRoute(destination: IPv4CIDR("192.0.2.0/24"), gateway: "link#2", interface: "en7", flags: "UCS"),
        ExternalRoute(destination: IPv4CIDR("0.0.0.0/1"), gateway: "10.8.0.1", interface: "utun42", flags: "UGSc"),
        ExternalRoute(destination: IPv4CIDR("128.0.0.0/1"), gateway: "10.8.0.1", interface: "utun42", flags: "UGSc")])
    return try ExternalObservation(capturedAtUptime: capturedAt, interfaces: [
        .init(name: "en7", isUp: true, isTunnelCandidate: false, addresses: [IPv4Address("192.0.2.5")],
              linkIndex: 2, networks: [IPv4CIDR("192.0.2.0/24")]),
        .init(name: "utun42", isUp: true, isTunnelCandidate: true, addresses: [IPv4Address("10.8.0.2")])],
        physicalPaths: [.init(service: "service-a", interface: "en7", gateway: IPv4Address(gateway), networks: [IPv4CIDR("192.0.2.0/24")])],
        routes: routes, observedDNSServers: [IPv4Address(dns)])
}
private func row(_ route: ExternalLeaseRoute, scoped: Bool = false) -> ExternalRoute {
    .init(destination: route.destination, gateway: route.gateway.description, interface: route.interface,
          flags: scoped ? "UGHS2I" : (route.destination.prefixLength == 32 ? "UGHS2" : "UGS2"))
}
private func plan(_ rules: String = "198.51.100.4", baseline: ExternalObservation? = nil) throws -> ExternalLeasePlan {
    try .prepare(rules: rules, observation: baseline ?? snapshot(), uptime: 101, clock: 10)
}
private final class Clock { var now = 11.0; var cancelled = false }
private final class Driver: ExternalRouteOperating {
    var applicationScope = false
    var scopedTrial = false
    var rows: Set<ExternalRoute>
    var dns = "10.8.0.53"
    var capturedAt: TimeInterval = 100
    var gateway = "192.0.2.1"
    var live: Set<UInt64> = []
    var receipts: [UInt64: ExternalLeaseRoute] = [:]
    var adds: [ExternalLeaseRoute] = []; var removes: [UInt64] = []
    var next = UInt64(1); var observeCount = 0
    var observationFailure = false; var eventFailure = false
    var nextObservationError: ExternalError?
    var rejectAt: Int?; var unknownAt: Int?; var unknownCreates = false
    var removeRefused = false; var removeRetainsRow = false; var omitAddRow = false
    var afterAdd: (() -> Void)?
    var afterRemove: (() -> Void)?
    init(_ initial: ExternalObservation? = nil) throws { rows = try (initial ?? snapshot()).routes }
    func observe() throws -> ExternalObservation {
        observeCount += 1
        if let error = nextObservationError { nextObservationError = nil; throw error }
        if observationFailure { throw ExternalLeaseFailure.observationFailed }
        return try snapshot(rows: rows, dns: dns, gateway: gateway, capturedAt: capturedAt)
    }
    func drainEvents() -> Bool { !eventFailure }
    func owns(_ token: UInt64) -> Bool { live.contains(token) }
    func add(_ route: ExternalLeaseRoute) -> ExternalAddResult {
        adds.append(route)
        if rejectAt == adds.count { rows.insert(row(route)); return .rejected } // Foreign EEXIST, never owned.
        if unknownAt == adds.count {
            if unknownCreates { rows.insert(row(route)) }
            return .uncertain
        }
        let token = next; next += 1; receipts[token] = route; live.insert(token)
        if !omitAddRow { rows.insert(row(route, scoped: scopedTrial)) }
        afterAdd?()
        return .acknowledged(token)
    }
    func remove(_ token: UInt64) -> ExternalRemoveResult {
        removes.append(token)
        guard !removeRefused, live.contains(token), let route = receipts[token] else { return .refused }
        live.remove(token)
        if !removeRetainsRow { rows.remove(row(route, scoped: scopedTrial)) }
        afterRemove?()
        return .acknowledged
    }
}
private final class Journal: ExternalLeaseJournaling {
    var began = 0; var finished = 0; var events: [String] = []
    var beginFails = false; var recordFailsAt: Int?; var finishFails = false
    var amends: [[ExternalLeaseRoute]] = []; var amendFails = false
    func begin(session: UUID, routes: [ExternalLeaseRoute]) throws {
        began += 1
        if beginFails { throw ExternalLeaseFailure.journalFailed }
    }
    func record(_ event: String, index: Int) throws {
        events.append("\(index):\(event)")
        if recordFailsAt == events.count { throw ExternalLeaseFailure.journalFailed }
    }
    func amend(routes: [ExternalLeaseRoute]) throws {
        if amendFails { throw ExternalLeaseFailure.journalFailed }
        amends.append(routes)
    }
    func finish() throws {
        finished += 1
        if finishFails { throw ExternalLeaseFailure.journalFailed }
    }
}
private func session(_ p: ExternalLeasePlan, _ driver: Driver, _ journal: Journal, _ clock: Clock = Clock()) -> ExternalLeaseTransaction {
    .init(plan: p, driver: driver, journal: journal, now: { clock.now }, uptime: { 101 }, cancelled: { clock.cancelled })
}

final class ExternalLeaseTests: XCTestCase {
    func testManagedApplicationCanOutliveTimerAndRecycleMoreThan48Hosts() throws {
        let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10, managed: true)
        let d = try Driver(), j = Journal(), clock = Clock()
        d.applicationScope = true
        d.scopedTrial = true
        let t = session(p, d, j, clock)
        t.start(consent: true)
        clock.now += 3600
        t.poll()
        XCTAssertEqual(t.state, .active)
        for i in 0..<70 {
            let address = UInt32(0x08080801 + i)
            try t.requireHosts([address])
            XCTAssertEqual(t.ownedCount, 2)
            try t.releaseHosts([address])
            XCTAssertEqual(t.ownedCount, 1)
        }
        XCTAssertEqual(j.amends.last, p.additions)
        clock.cancelled = true
        t.poll()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(d.removes.count, 71)
        XCTAssertEqual(t.postObservation, .unchanged)
    }

    func testApplicationCannotRecyclePinnedPreflightAddress() throws {
        let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10, managed: true)
        let d = try Driver(), j = Journal()
        d.applicationScope = true
        d.scopedTrial = true
        let t = session(p, d, j)
        t.start(consent: true)
        XCTAssertThrowsError(try t.releaseHosts([0xdf050505]))
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.postObservation, .unchanged)
    }

    func testBoundApplicationAddsOnlyNewHostsAndRevokesInReverse() throws {
        let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10)
        let d = try Driver(), j = Journal(), clock = Clock()
        d.applicationScope = true
        d.scopedTrial = true
        let t = session(p, d, j, clock)
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        let flows = try ["8.8.8.8", "8.8.8.9"].map { try IPv4Address($0).rawValue }
        try t.requireHosts(flows)
        try t.requireHosts(flows)
        XCTAssertEqual(d.adds.count, 3)
        XCTAssertTrue(d.adds.allSatisfy { $0.destination.prefixLength == 32 })
        XCTAssertEqual(j.amends.count, 1)
        XCTAssertEqual(j.amends.first, d.adds)
        XCTAssertThrowsError(try t.requireHosts([flows[0], flows[0]]))
        clock.now += 121
        t.poll()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(d.removes, [3, 2, 1])
    }

    func testScopedApplicationRejectsUnsafeBatchAndHonorsCapacity() throws {
        for bad in ["192.168.1.1", "198.18.2.2", "10.1.0.1", "100.64.0.1", "10.8.0.53", "127.0.0.1", "0.0.0.0"] {
            let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10)
            let d = try Driver(), j = Journal()
            d.applicationScope = true
            d.scopedTrial = true
            let t = session(p, d, j)
            t.start(consent: true)
            XCTAssertThrowsError(try t.requireHosts([IPv4Address("8.8.8.8").rawValue, IPv4Address(bad).rawValue]))
            XCTAssertEqual(d.adds.count, 1)
            XCTAssertEqual(t.state, .closed)
        }
        let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10)
        let d = try Driver(), j = Journal()
        d.applicationScope = true
        d.scopedTrial = true
        let t = session(p, d, j)
        t.start(consent: true)
        let base: UInt32 = 0x08080800
        for i in 0..<47 { try t.requireHosts([base + UInt32(i)]) }
        XCTAssertThrowsError(try t.requireHosts([base + 47]))
        XCTAssertEqual(d.adds.count, 48)
        XCTAssertEqual(d.removes.count, 48)
        XCTAssertEqual(t.state, .closed)
    }

    func testScopedHostTrialRequiresDedicatedDriverAndStopsOnDeadline() throws {
        let p = try ExternalLeasePlan.interfaceTrial(observation: snapshot(), uptime: 101, clock: 10)
        XCTAssertEqual(p.additions.map { $0.destination.description }, ["1.1.1.1/32"])
        let d = try Driver(), j = Journal(), clock = Clock()
        let mismatch = session(p, d, j)
        mismatch.start(consent: true)
        XCTAssertEqual(mismatch.failure, .invalidState)
        d.scopedTrial = true
        let reverse = session(try plan(), d, j)
        reverse.start(consent: true)
        XCTAssertEqual(reverse.failure, .invalidState)
        XCTAssertTrue(d.adds.isEmpty)
        let t = session(p, d, j, clock)
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        clock.now += 16
        t.poll()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(d.removes, [1])
    }
    func testScopedTrialRejectsConflictsAndCannotRemoveUnscopedReplacement() throws {
        let p = try ExternalLeasePlan.interfaceTrial(observation: snapshot(), uptime: 101, clock: 10)
        let d = try Driver(), j = Journal()
        d.scopedTrial = true
        let t = session(p, d, j)
        t.start(consent: true)
        let route = try XCTUnwrap(d.adds.first)
        XCTAssertThrowsError(try ExternalLeasePlan.interfaceTrial(observation: d.observe(), uptime: 101, clock: 10))
        d.rows.remove(row(route, scoped: true))
        d.rows.insert(row(route))
        t.stop()
        XCTAssertTrue(d.removes.isEmpty)
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertThrowsError(try ExternalLeasePlan.interfaceTrial(observation: d.observe(), uptime: 101, clock: 10))
        XCTAssertThrowsError(try ExternalLeasePlan.interfaceTrial(observation: snapshot(dns: "1.1.1.1"), uptime: 101, clock: 10))
    }
    func testControlledLifetimeOutlivesTrialButStillStopsOnCancellation() throws {
        let p = try ExternalLeasePlan.prepare(rules: "198.51.100.4", observation: snapshot(),
            uptime: 101, clock: 10, controlledLifetime: true)
        let d = try Driver(), j = Journal(), clock = Clock()
        let t = session(p, d, j, clock)
        t.start(consent: true)
        clock.now += 3600; t.poll()
        XCTAssertEqual(t.state, .active)
        clock.cancelled = true; t.poll()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.ownedCount, 0)
        XCTAssertEqual(d.removes, [1])
    }
    func testRequiresSeparateConsentAndDoesNotUpgradePreview() throws {
        let p = try plan(), d = try Driver(), j = Journal(); let t = session(p, d, j)
        XCTAssertFalse(p.preview.canApply); t.start(consent: false)
        XCTAssertEqual(t.failure, .consentRequired); XCTAssertEqual(d.adds.count, 0); XCTAssertEqual(j.began, 0)
        t.start(consent: true); XCTAssertTrue(d.adds.isEmpty)
    }
    func testActualPlannerAndFiniteExecutionBudget() throws {
        for input in ["198.51.100.0/23", "0.0.0.0/0", "192.0.2.4", "10.8.0.53", "example.invalid", "::1"] {
            XCTAssertThrowsError(try plan(input))
        }
        XCTAssertThrowsError(try plan((0..<9).map { "198.51.100.\($0 * 4 + 1)" }.joined(separator: "\n")))
        XCTAssertEqual(try plan("198.51.100.0/24").additions.count, 1)
    }
    func testStaleReviewClockAndCancellationPreventWrites() throws {
        for time in [9.0, 40.0, Double.nan, Double.infinity] {
            let c = Clock(); c.now = time
            let d = try Driver(), j = Journal(); let t = session(try plan(), d, j, c)
            t.start(consent: true); XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(t.failure, .expired)
        }
        let c = Clock(); c.cancelled = true
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j, c)
        t.start(consent: true); XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(t.failure, .cancelled)
    }
    func testFreshObservationIDDoesNotInvalidateEquivalentSnapshot() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true); XCTAssertEqual(t.state, .active)
        XCTAssertEqual(j.events, ["0:willAdd", "0:addAcknowledged", "0:addReadback"])
        t.stop(); XCTAssertEqual(t.state, .closed); XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(j.finished, 1); XCTAssertEqual(d.removes, [1])
    }
    func testChangedNetworkBeforeStartRejectsWithoutJournalOrWrite() throws {
        let d = try Driver(), j = Journal(); d.dns = "10.8.0.54"
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(t.failure, .networkChanged); XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(j.began, 0)
        XCTAssertEqual(t.snapshotChangeSummary,
                       "interfaces_changed=false physical_paths_changed=false dns_changed=true routes_added=0 routes_removed=0")
    }
    func testUnrelatedRouteChangeIsStillRejectedWithCountOnlyDiagnostic() throws {
        let d = try Driver(), j = Journal()
        d.rows.insert(ExternalRoute(destination: try IPv4CIDR("203.0.113.0/24"),
                                    gateway: "10.8.0.1", interface: "utun42", flags: "UGSc"))
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(t.failure, .networkChanged)
        XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(j.began, 0)
        XCTAssertEqual(t.snapshotChangeSummary,
                       "interfaces_changed=false physical_paths_changed=false dns_changed=false routes_added=1 routes_removed=0")
        XCTAssertFalse(t.snapshotChangeSummary!.contains("203.0.113"))
        XCTAssertEqual(t.snapshotRouteChangeShapes, "ifref_only=false;added=[p24/f=UGSc/if=utun/gw=ipv4/expired=false];removed=[];epoch_added=[p24/f=UGSc/if=utun/gw=ipv4/expired=false];epoch_removed=[]")
        XCTAssertFalse(t.snapshotRouteChangeShapes!.contains("10.8.0.1"))
        XCTAssertFalse(t.snapshotRouteChangeShapes!.contains("utun42"))
    }
    // ADR-EX-INT-11: cloned neighbor cache rows (/32, exactly UHLWI/UHLWIi) are dropped
    // from the epoch view; churn confined to them no longer terminates the lease.
    func testClonedNeighborCacheChurnNoLongerTerminatesLease() throws {
        let old = ExternalRoute(destination: try IPv4CIDR("192.0.2.1/32"),
                                gateway: "0:1:2:3:4:5", interface: "en7", flags: "UHLWI", isExpired: true)
        let baseline = try snapshot(rows: snapshot().routes.union([old]))
        let churn = [
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: old.interface, flags: "UHLWIi", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: "0:1:2:3:4:6", interface: old.interface, flags: "UHLWIi", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: "en8", flags: "UHLWIi", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: old.interface, flags: "UHLWIi", isExpired: false)
        ]
        for changed in churn {
            let driver = try Driver(baseline); driver.rows.remove(old); driver.rows.insert(changed)
            let transaction = session(try plan(baseline: baseline), driver, Journal())
            transaction.start(consent: true)
            XCTAssertEqual(transaction.state, .active)
            XCTAssertNil(transaction.failure)
            transaction.stop()
            XCTAssertEqual(transaction.state, .closed)
            XCTAssertEqual(transaction.postObservation, .unchanged)
        }
        // Disappearance of the cache row is equally ignored.
        let vanished = try Driver(baseline); vanished.rows.remove(old)
        let transaction = session(try plan(baseline: baseline), vanished, Journal())
        transaction.start(consent: true)
        XCTAssertEqual(transaction.state, .active)
        transaction.stop()
        XCTAssertEqual(transaction.state, .closed)
        XCTAssertEqual(transaction.postObservation, .unchanged)
    }
    // The same field changes on a non-exempt row still terminate the lease.
    func testFieldChangesOnNonExemptRowsStillTerminateLease() throws {
        let old = ExternalRoute(destination: try IPv4CIDR("192.0.2.1/32"),
                                gateway: "0:1:2:3:4:5", interface: "en7", flags: "UHLWIS", isExpired: true)
        let baseline = try snapshot(rows: snapshot().routes.union([old]))
        let changes = [
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: old.interface, flags: "UHLWISi", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: "0:1:2:3:4:6", interface: old.interface, flags: "UHLWIS", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: "en8", flags: "UHLWIS", isExpired: true),
            ExternalRoute(destination: old.destination, gateway: old.gateway, interface: old.interface, flags: "UHLWIS", isExpired: false)
        ]
        for changed in changes {
            let driver = try Driver(baseline); driver.rows.remove(old); driver.rows.insert(changed)
            let transaction = session(try plan(baseline: baseline), driver, Journal())
            transaction.start(consent: true)
            XCTAssertEqual(transaction.failure, .networkChanged)
            XCTAssertTrue(driver.adds.isEmpty)
            XCTAssertFalse(transaction.snapshotRouteChangeShapes!.contains(old.gateway))
        }
    }
    func testInterfaceReferenceExceptionNeverChangesOwnedRouteReadback() throws {
        let driver = try Driver(), journal = Journal()
        let prepared = try plan()
        let transaction = session(prepared, driver, journal)
        transaction.start(consent: true)
        XCTAssertEqual(transaction.state, .active)
        let original = row(prepared.additions[0])
        driver.rows.remove(original)
        driver.rows.insert(ExternalRoute(destination: original.destination, gateway: original.gateway,
                                         interface: original.interface, flags: original.flags + "i"))
        transaction.poll()
        XCTAssertEqual(transaction.state, .recoveryRequired)
        XCTAssertTrue(driver.removes.isEmpty)
        XCTAssertEqual(transaction.ownedCount, 1)
        XCTAssertEqual(journal.finished, 0)
    }
    func testBridgeNeighborReplacingAnOwnedRowCannotGrantDeletion() throws {
        let d = try Driver(), j = Journal(), p = try plan()
        let t = session(p, d, j)
        t.start(consent: true)
        let replacement = try XCTUnwrap(ExternalRouteTable.parse(Data(
            "Internet:\nDestination Gateway Flags Netif Expire\n198.51.100.4 a.b.c.d.e.f UHLWI en7 90\n".utf8
        )).first)
        d.rows.remove(row(p.additions[0]))
        d.rows.insert(replacement)
        t.poll()
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(t.failure, .readbackFailed)
        XCTAssertTrue(d.removes.isEmpty)
        XCTAssertTrue(d.rows.contains(replacement))
        XCTAssertEqual(j.finished, 0)
    }

    func testExistingDirectRoutesAreNeverClaimedOrDeleted() throws {
        let single = try plan().additions[0]
        let baseline = try snapshot(rows: snapshot().routes.union([row(single)]))
        let d = try Driver(baseline), j = Journal()
        let t = session(try plan("198.51.100.4\n203.0.113.4", baseline: baseline), d, j)
        t.start(consent: true); XCTAssertEqual(t.state, .active); XCTAssertEqual(d.adds.count, 1)
        t.stop(); XCTAssertTrue(d.rows.contains(row(single))); XCTAssertEqual(d.removes, [1])
    }
    func testOnlyBorrowedRowsCreateNoLeaseOrJournal() throws {
        let p = try plan(), baseline = try snapshot(rows: snapshot().routes.union([row(p.additions[0])]))
        let d = try Driver(baseline), j = Journal(); let t = session(try plan(baseline: baseline), d, j)
        t.start(consent: true); XCTAssertEqual(t.state, .closed); XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(j.began, 0)
    }
    func testPartialAddFailureRollsBackOnlyPriorSuccessfulRows() throws {
        let d = try Driver(), j = Journal(); d.rejectAt = 2
        let t = session(try plan("198.51.100.4\n203.0.113.4"), d, j)
        t.start(consent: true)
        XCTAssertEqual(t.state, .closed); XCTAssertEqual(t.failure, .routeRejected); XCTAssertEqual(d.removes, [1])
        XCTAssertTrue(d.rows.contains(row(d.adds[1]))); XCTAssertEqual(j.finished, 1)
    }
    func testUnknownAddCannotBeAdoptedFromIdenticalReadback() throws {
        let d = try Driver(), j = Journal(); d.unknownAt = 1; d.unknownCreates = true
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(t.failure, .routeUncertain)
        XCTAssertTrue(d.removes.isEmpty); XCTAssertEqual(j.finished, 0)
    }
    func testUnknownSecondWriteStillDrainsKnownPriorReceipt() throws {
        let d = try Driver(), j = Journal(); d.unknownAt = 2
        let t = session(try plan("198.51.100.4\n203.0.113.4"), d, j); t.start(consent: true)
        XCTAssertEqual(d.removes, [1]); XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(j.finished, 0)
    }
    func testAddAckWithoutReadbackIsNotActive() throws {
        let d = try Driver(), j = Journal(); d.omitAddRow = true
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(t.failure, .readbackFailed); XCTAssertEqual(t.state, .closed)
        XCTAssertTrue(d.removes.isEmpty) // Already absent; never delete the covering VPN route.
    }
    func testDNSChangeDuringAddRollsBackAndReportsChangedSnapshot() throws {
        let d = try Driver(), j = Journal(); d.afterAdd = { d.dns = "10.8.0.54" }
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(t.state, .closed); XCTAssertEqual(t.failure, .networkChanged)
        XCTAssertEqual(d.removes, [1]); XCTAssertEqual(t.postObservation, .changed)
    }
    func testTransientObservationFailureStopsAndReportsSafeCategory() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        d.nextObservationError = .changedDuringRead
        t.poll()
        XCTAssertEqual(t.failure, .observationFailed)
        XCTAssertEqual(t.observationErrorCode, "changedDuringRead")
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.ownedCount, 0)
        XCTAssertEqual(d.removes, [1])
        XCTAssertEqual(t.postObservation, .unchanged)
    }
    func testIdleLeaseExpirationAndRepeatedStop() throws {
        let c = Clock(), d = try Driver(), j = Journal(); let t = session(try plan(), d, j, c)
        t.start(consent: true); c.now = 71; t.poll(); t.stop(); t.poll(); t.start(consent: true)
        XCTAssertEqual(t.state, .closed); XCTAssertEqual(t.failure, .expired)
        XCTAssertEqual(d.adds.count, 1); XCTAssertEqual(d.removes, [1])
    }
    func testCancellationImmediatelyAfterAcknowledgedAddRollsBack() throws {
        let c = Clock(), d = try Driver(), j = Journal(); d.afterAdd = { c.cancelled = true }
        let t = session(try plan(), d, j, c); t.start(consent: true)
        XCTAssertEqual(t.state, .closed); XCTAssertEqual(t.failure, .cancelled); XCTAssertEqual(d.removes, [1])
    }
    func testSameFieldReplacementRevokesOwnershipPermanently() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true); d.live.remove(1); t.poll(); t.stop()
        XCTAssertEqual(t.state, .recoveryRequired); XCTAssertTrue(d.removes.isEmpty); XCTAssertEqual(j.finished, 0)
    }
    func testEventGapNeverAuthorizesDelete() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true); d.eventFailure = true; t.poll()
        XCTAssertEqual(t.state, .recoveryRequired); XCTAssertTrue(d.removes.isEmpty)
    }
    func testForeignDifferentGatewayIsRetained() throws {
        let p = try plan(), d = try Driver(), j = Journal(); let t = session(p, d, j)
        t.start(consent: true); d.rows.remove(row(p.additions[0]))
        d.rows.insert(.init(destination: p.additions[0].destination, gateway: "192.0.2.254", interface: "en7", flags: "UGHS2"))
        t.stop(); XCTAssertEqual(t.state, .recoveryRequired); XCTAssertTrue(d.removes.isEmpty)
    }
    func testScopedSameKeyPreventsCleanupDeletion() throws {
        let p = try plan(), d = try Driver(), j = Journal(); let t = session(p, d, j)
        t.start(consent: true)
        d.rows.insert(.init(destination: p.additions[0].destination, gateway: "192.0.2.1", interface: "en7", flags: "UGHSI"))
        t.stop(); XCTAssertEqual(t.state, .recoveryRequired); XCTAssertTrue(d.removes.isEmpty)
    }
    func testExternalAbsenceDoesNotRequireReclaimedReceipt() throws {
        let p = try plan(), d = try Driver(), j = Journal(); let t = session(p, d, j)
        t.start(consent: true); d.rows.remove(row(p.additions[0])); d.live.remove(1)
        t.stop(); XCTAssertEqual(t.state, .closed); XCTAssertTrue(d.removes.isEmpty); XCTAssertEqual(j.finished, 1)
    }
    func testDeleteRefusalAndFalseReadbackStayUnconfirmed() throws {
        for retain in [false, true] {
            let d = try Driver(), j = Journal(); d.removeRefused = !retain; d.removeRetainsRow = retain
            let t = session(try plan(), d, j); t.start(consent: true); t.stop(); t.stop()
            XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(d.removes, [1]); XCTAssertEqual(j.finished, 0)
        }
    }
    func testCleanupReadFailureRetainsJournalAndReceipt() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true); d.observationFailure = true; t.stop()
        XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(t.postObservation, .notObserved); XCTAssertEqual(j.finished, 0)
    }
    func testDeleteAckThenObservationFailureKeepsMarkerWithoutRetry() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true)
        d.afterRemove = { d.nextObservationError = .changedDuringRead }
        t.stop()
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(t.ownedCount, 1)
        XCTAssertEqual(j.finished, 0)
        XCTAssertEqual(t.cleanupDiagnostic, "stage=afterDeleteObservation reason=changedDuringRead")
        XCTAssertEqual(d.rows, try snapshot().routes) // Route gone, but readback not proven.
        XCTAssertEqual(t.postObservation, .unchanged) // Later comparison does not confer ownership.
        t.stop()
        XCTAssertEqual(d.removes, [1]) // No retry or retroactive promotion to success.
        XCTAssertEqual(j.finished, 0)
    }
    func testObservationFailureBeforeDeleteDoesNotWrite() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan(), d, j)
        t.start(consent: true); d.nextObservationError = .changedDuringRead
        t.stop()
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertTrue(d.removes.isEmpty)
        XCTAssertEqual(j.finished, 0)
        XCTAssertEqual(t.cleanupDiagnostic, "stage=beforeDeleteObservation reason=changedDuringRead")
    }
    func testStopDeletesInReverseAcknowledgedOrder() throws {
        let d = try Driver(), j = Journal(); let t = session(try plan("198.51.100.4\n203.0.113.4"), d, j)
        t.start(consent: true); t.stop(); XCTAssertEqual(d.removes, [2, 1]); XCTAssertEqual(t.state, .closed)
    }
    func testJournalBeginFailurePreventsAllRouteWrites() throws {
        let d = try Driver(), j = Journal(); j.beginFails = true
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertTrue(d.adds.isEmpty); XCTAssertEqual(t.state, .recoveryRequired)
    }
    func testJournalFailureAfterAckKeepsRecoveryMarker() throws {
        let d = try Driver(), j = Journal(); j.recordFailsAt = 2
        let t = session(try plan(), d, j); t.start(consent: true)
        XCTAssertEqual(d.removes, [1]); XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(j.finished, 0)
    }
    func testJournalFinishFailureDoesNotClaimCleanTermination() throws {
        let d = try Driver(), j = Journal(); j.finishFails = true
        let t = session(try plan(), d, j); t.start(consent: true); t.stop()
        XCTAssertEqual(t.state, .recoveryRequired); XCTAssertEqual(t.failure, .journalFailed)
    }
    func testRedactedPlanHasNoAutomaticNetworkValues() throws {
        let p = try plan(); XCTAssertFalse(String(reflecting: p).contains("198.51"))
        XCTAssertTrue(Mirror(reflecting: p).children.isEmpty)
    }
}

/// ADR-EX-INT-16: one table before and one after a batch. Every member still has its
/// own kernel receipt; a failure anywhere in the batch must undo exactly what is proven.
final class ExternalLeaseBatchTests: XCTestCase {
    private let base = UInt32(0x08080800)
    private func hosts(_ range: Range<UInt32>) -> [UInt32] { range.map { base + $0 } }
    private func application(_ d: Driver, _ j: Journal, _ clock: Clock = Clock()) throws -> ExternalLeaseTransaction {
        d.applicationScope = true
        d.scopedTrial = true
        let p = try ExternalLeasePlan.applicationSession(observation: snapshot(), uptime: 101, clock: 10, managed: true)
        let t = session(p, d, j, clock)
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        return t
    }

    func testTableReadsDoNotGrowWithTheNumberOfHosts() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        XCTAssertEqual(d.observeCount, 2)
        for start in stride(from: UInt32(0), to: 40, by: 8) {
            d.observeCount = 0
            try t.requireHosts(hosts(start..<(start + 8)))
            XCTAssertEqual(d.observeCount, 2)
        }
        d.observeCount = 0
        try t.updateHosts(release: hosts(0..<8), add: hosts(40..<48))
        XCTAssertEqual(d.observeCount, 3)
        XCTAssertEqual(t.ownedCount, 41)
        XCTAssertEqual(j.amends.last?.map { $0.destination.networkAddress.rawValue }.suffix(8), ArraySlice(hosts(40..<48)))
        d.observeCount = 0
        t.stop()
        XCTAssertEqual(d.observeCount, 3) // before, after and the closing comparison
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(d.rows, try snapshot().routes)
        XCTAssertEqual(j.finished, 1)
    }

    func testConflictAppearingInsideABatchUndoesTheWholeBatch() throws {
        // A covering route, a second row for a member already added, and a DNS change.
        let changes: [(Driver) throws -> Void] = [
            { $0.rows.insert(.init(destination: try IPv4CIDR("8.8.8.0/24"), gateway: "10.8.0.1", interface: "utun42", flags: "UGSc")) },
            { $0.rows.insert(.init(destination: try IPv4CIDR("203.0.113.0/24"), gateway: "10.8.0.1", interface: "utun42", flags: "UGSc")) },
            { $0.dns = "10.8.0.54" }
        ]
        for change in changes {
            let d = try Driver(), j = Journal(), t = try application(d, j)
            d.afterAdd = { if d.adds.count == 4 { try! change(d) } }
            XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
            XCTAssertEqual(t.state, .closed)
            XCTAssertEqual(t.failure, .networkChanged)
            XCTAssertEqual(t.ownedCount, 0)
            XCTAssertEqual(Set(d.removes), Set(1...9))
            XCTAssertFalse(d.rows.contains { $0.flags.contains("2") })
            XCTAssertEqual(j.finished, 1)
        }
    }

    func testSecondRowForAMemberIsNeverDeleted() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        let foreign = ExternalRoute(destination: try IPv4CIDR("8.8.8.1/32"), gateway: "192.0.2.254", interface: "en7", flags: "UGHS")
        d.afterAdd = { if d.adds.count == 4 { d.rows.insert(foreign) } }
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(t.ownedCount, 1)
        XCTAssertFalse(d.removes.contains(3)) // Two rows with that key: ambiguous, left alone.
        XCTAssertEqual(d.removes.count, 8)
        XCTAssertTrue(d.rows.contains(foreign))
        XCTAssertEqual(j.finished, 0)
    }

    func testLostReceiptStopsTheBatchBeforeTheNextWrite() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        d.afterAdd = { if d.adds.count == 4 { d.live.remove(3) } }
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(d.adds.count, 4)
        XCTAssertEqual(d.removes, [4, 2, 1])
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(t.ownedCount, 1)
        XCTAssertEqual(j.finished, 0)
    }

    func testReceiptLostOnTheLastMemberIsStillNoticed() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        d.afterAdd = { if d.adds.count == 9 { d.live.remove(9) } }
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(t.failure, .readbackFailed)
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertFalse(d.removes.contains(9))
    }

    func testRefusedAndUnknownAddsInsideABatch() throws {
        for unknown in [false, true] {
            let d = try Driver(), j = Journal(), t = try application(d, j)
            if unknown { d.unknownAt = 5; d.unknownCreates = true } else { d.rejectAt = 5 }
            XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
            XCTAssertEqual(d.adds.count, 5)
            XCTAssertEqual(d.removes, [4, 3, 2, 1])
            XCTAssertEqual(t.state, unknown ? .recoveryRequired : .closed)
            XCTAssertEqual(j.finished, unknown ? 0 : 1)
        }
    }

    func testJournalFailureAtAnyPointKeepsTheMarker() throws {
        // 24 records for eight members: willAdd and addAcknowledged for each, then the readbacks.
        for offset in 1...24 {
            let d = try Driver(), j = Journal(), t = try application(d, j)
            j.recordFailsAt = j.events.count + offset
            XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
            XCTAssertEqual(t.state, .recoveryRequired, "record \(offset)")
            XCTAssertEqual(j.finished, 0)
            XCTAssertEqual(d.adds.count, 1 + min(8, offset / 2))
            // Every write that happened is covered by the marker and was undone.
            let marker = try XCTUnwrap(j.amends.last)
            XCTAssertTrue(d.adds.allSatisfy(marker.contains))
            XCTAssertEqual(d.rows, try snapshot().routes)
        }
        let d = try Driver(), j = Journal(), t = try application(d, j)
        j.amendFails = true
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(d.adds.count, 1)
        XCTAssertEqual(t.state, .recoveryRequired)
    }

    func testMissingReadbackOfOneMemberUndoesTheOthers() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        d.afterAdd = { if d.adds.count == 9 { d.rows.remove(row(d.adds[5], scoped: true)) } }
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(t.failure, .readbackFailed)
        XCTAssertEqual(d.removes.count, 8)
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(d.rows, try snapshot().routes)
    }

    func testCancellationInsideABatchStopsFurtherWrites() throws {
        let d = try Driver(), j = Journal(), clock = Clock(), t = try application(d, j, clock)
        d.afterAdd = { if d.adds.count == 3 { clock.cancelled = true } }
        XCTAssertThrowsError(try t.requireHosts(hosts(0..<8)))
        XCTAssertEqual(d.adds.count, 3)
        XCTAssertEqual(t.failure, .cancelled)
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(d.removes, [3, 2, 1])
    }

    func testChangeBetweenReleaseAndAddWritesNothingNew() throws {
        let d = try Driver(), j = Journal(), t = try application(d, j)
        try t.requireHosts(hosts(0..<8))
        d.afterRemove = { d.dns = "10.8.0.54" }
        XCTAssertThrowsError(try t.updateHosts(release: hosts(0..<4), add: hosts(8..<16)))
        XCTAssertEqual(d.adds.count, 9)
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.failure, .networkChanged)
        XCTAssertFalse(d.rows.contains { $0.flags.contains("2") })
    }

    // ADR-EX-INT-17: between two full reads only receipts, time and cancellation are checked.
    func testWatchReadsNoTableAndStillEndsTheLease() throws {
        let ends: [(ExternalLeaseFailure, (Driver, Clock) -> Void)] = [
            (.networkChanged, { d, _ in d.live.remove(5) }), (.networkChanged, { d, _ in d.eventFailure = true }),
            (.cancelled, { _, c in c.cancelled = true }), (.expired, { _, c in c.now -= 1 })
        ]
        for (failure, change) in ends {
            let d = try Driver(), j = Journal(), clock = Clock(), t = try application(d, j, clock)
            try t.requireHosts(hosts(0..<8))
            d.observeCount = 0
            for _ in 0..<50 { clock.now += 1; t.watch() }
            XCTAssertEqual(d.observeCount, 0)
            XCTAssertEqual(t.state, .active)
            change(d, clock)
            t.watch()
            XCTAssertEqual(t.failure, failure)
            XCTAssertEqual(t.state, failure == .networkChanged ? .recoveryRequired : .closed)
        }
    }

    func testCleanupReadFailures() throws {
        // Nothing written yet: go on one at a time instead of leaving nine routes behind.
        var d = try Driver(), j = Journal(), t = try application(d, j)
        try t.requireHosts(hosts(0..<8))
        d.nextObservationError = .changedDuringRead
        t.stop()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(d.removes, Array((1...9).reversed()))
        XCTAssertEqual(j.finished, 1)
        // Deleted, but the table after it cannot be read: not proven, so the marker stays.
        d = try Driver(); j = Journal(); t = try application(d, j)
        try t.requireHosts(hosts(0..<8))
        let last = d
        d.afterRemove = { if last.removes.count == 9 { last.nextObservationError = .changedDuringRead } }
        t.stop()
        XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(t.ownedCount, 9)
        XCTAssertEqual(j.finished, 0)
        XCTAssertEqual(d.rows, try snapshot().routes)
        t.stop()
        XCTAssertEqual(d.removes.count, 9)
    }
}

final class ExternalLeaseRefreshTests: XCTestCase {
    private func segmentedSnapshot() throws -> ExternalObservation {
        var rows = try snapshot().routes.filter { $0.destination.prefixLength != 1 }
        for length in 1...8 {
            let cidr = try IPv4CIDR(address: IPv4Address(rawValue: 1 << (32 - length)), prefixLength: length)
            rows.insert(.init(destination: cidr, gateway: "10.8.0.2", interface: "utun42", flags: "UGSc"))
        }
        return try snapshot(rows: rows)
    }

    func testSegmentedLeasePreservesStaticRouteRefreshesDNSAndRestoresBaseline() throws {
        let baseline = try segmentedSnapshot()
        let d = try Driver(baseline), j = Journal()
        let p = try ExternalLeasePlan.prepare(rules: "64.1.2.0/24\n203.0.113.5", observation: baseline,
                                              uptime: 101, clock: 10, controlledLifetime: true)
        XCTAssertEqual(p.preview.topology.pattern, .segmentedDefault)
        let t = ExternalLeaseTransaction(plan: p, driver: d, journal: j, now: { 11 }, uptime: { 101 },
                                         refreshableDestinations: [try IPv4CIDR("203.0.113.5/32")])
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        t.refreshResolved(try answers(["203.0.113.7"]))
        XCTAssertEqual(t.state, .active)
        XCTAssertEqual(d.adds.count, 3)
        XCTAssertEqual(d.removes.count, 1)
        XCTAssertTrue(d.rows.contains(try row(route("64.1.2.0/24"))))
        XCTAssertTrue(d.rows.contains(try row(route("203.0.113.7/32"))))
        t.stop()
        XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(t.ownedCount, 0)
        XCTAssertEqual(d.rows, baseline.routes)
        XCTAssertEqual(j.finished, 1)
    }

    func testLosingSegmentBeforeOrAfterApplyNeverRecreatesMissingRoute() throws {
        for afterStart in [false, true] {
            let baseline = try segmentedSnapshot()
            let d = try Driver(baseline), j = Journal()
            let t = session(try plan(baseline: baseline), d, j)
            if afterStart { t.start(consent: true); XCTAssertEqual(t.state, .active) }
            let lost = try XCTUnwrap(baseline.routes.first { $0.destination.prefixLength == 3 })
            d.rows.remove(lost)
            if afterStart { t.poll() } else { t.start(consent: true) }
            XCTAssertEqual(t.failure, .networkChanged)
            XCTAssertEqual(d.adds.count, afterStart ? 1 : 0)
            XCTAssertEqual(d.removes.count, afterStart ? 1 : 0)
            XCTAssertEqual(t.ownedCount, 0)
            XCTAssertEqual(d.rows, baseline.routes.subtracting([lost]))
        }
    }

    private func route(_ cidr: String) throws -> ExternalLeaseRoute {
        try ExternalLeaseRoute(destination: IPv4CIDR(cidr), gateway: IPv4Address("192.0.2.1"), interface: "en7")
    }
    private func sustained(_ rules: String = "198.51.100.4", _ refreshable: Set<String> = ["198.51.100.4/32"],
                           _ driver: Driver, _ journal: Journal, _ clock: Clock = Clock()) throws -> ExternalLeaseTransaction {
        let plan = try ExternalLeasePlan.prepare(rules: rules, observation: snapshot(), uptime: 101, clock: 10,
                                                 controlledLifetime: true)
        return ExternalLeaseTransaction(plan: plan, driver: driver, journal: journal,
                                        now: { clock.now }, uptime: { 101 }, cancelled: { clock.cancelled },
                                        refreshableDestinations: Set(refreshable.map { try! IPv4CIDR($0) }))
    }
    private func answers(_ hosts: [String]) throws -> ExternalDomainExpansion {
        let ips = try hosts.map(IPv4Address.init)
        return try ExternalDomainResolver.expand(domains: [.init(name: "test.example", suffixApex: false)],
                                                  budget: 8, resolve: { _ in ips })
    }

    /// Virtual time, synthetic answers and in-memory receipts. Does not measure
    /// real two-hour resource usage, XPC timing or the system DNS resolver.
    func testVirtualTwoHoursOfNeighborChurnAndRepeatedDNSRotation() throws {
        let d = try Driver(), j = Journal(), clock = Clock()
        let baseline = d.rows
        let fixed = "198.51.100.40"
        let a = ["203.0.113.1", "203.0.113.3"]
        let b = ["203.0.113.5", "203.0.113.7"]
        let initial = try answers(a)
        let p = try ExternalLeasePlan.prepare(rules: ([fixed] + a).joined(separator: "\n"),
                                              observation: snapshot(), uptime: 101, clock: 10, controlledLifetime: true)
        let t = ExternalLeaseTransaction(plan: p, driver: d, journal: j, now: { clock.now },
                                         uptime: { 90 + clock.now }, refreshableDestinations: initial.destinations)
        let cloned = ExternalRoute(destination: try IPv4CIDR("192.0.2.9/32"), gateway: "1:2:3:4:5:6",
                                   interface: "en7", flags: "UHLWIi")
        t.start(consent: true)
        var timer = ExternalDomainRefresh(startedAt: clock.now)
        var active = a, cycles = 0, failures = 0
        for tick in 1...14_400 {
            clock.now += 0.5
            d.capturedAt = clock.now + 90
            if tick.isMultiple(of: 2) { d.rows.remove(cloned) } else { d.rows.insert(cloned) }
            t.poll()
            guard t.state == .active else { return XCTFail("Unexpected close at tick \(tick)") }
            guard timer.begin(at: clock.now) else { continue }
            cycles += 1
            XCTAssertTrue(timer.finish(at: clock.now))
            if cycles.isMultiple(of: 10) {
                failures += 1
                t.refreshResolved(nil)
            } else {
                active = active == a ? b : a
                t.refreshResolved(try answers(active))
            }
            let expected = try Set(([fixed] + active).map { row(try route($0 + "/32")) })
            XCTAssertEqual(d.rows, baseline.union(expected))
            XCTAssertEqual(t.ownedCount, 3)
            XCTAssertEqual(d.live.count, 3)
            XCTAssertEqual(j.finished, 0)
        }
        XCTAssertEqual(cycles, 120)
        XCTAssertEqual(failures, 12)
        XCTAssertEqual(j.amends.count, 108)
        XCTAssertEqual(d.adds.count, 219)
        t.stop()
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.postObservation, .unchanged)
        XCTAssertEqual(j.finished, 1)
        XCTAssertEqual(d.rows, baseline)
        XCTAssertEqual(d.removes.count, d.adds.count)
        XCTAssertTrue(d.live.isEmpty)
    }

    func testNetworkSwitchAndCancellationFenceLateDNSCompletion() throws {
        for cancel in [false, true] {
            let d = try Driver(), j = Journal(), clock = Clock()
            let baseline = d.rows
            let t = try sustained("198.51.100.4\n203.0.113.1\n203.0.113.3", ["198.51.100.4/32"], d, j, clock)
            t.start(consent: true)
            var timer = ExternalDomainRefresh(startedAt: clock.now)
            clock.now += 60
            XCTAssertTrue(timer.begin(at: clock.now))
            if cancel { clock.cancelled = true } else { d.gateway = "192.0.2.254" }
            t.poll()
            XCTAssertTrue(timer.finish(at: clock.now + 1))
            t.refreshResolved(try answers(["198.51.100.6"]))
            t.poll()
            t.stop()
            XCTAssertEqual(t.state, .closed)
            XCTAssertEqual(t.failure, cancel ? .cancelled : .networkChanged)
            XCTAssertEqual(t.ownedCount, 0)
            XCTAssertEqual(d.adds.count, 3)
            XCTAssertEqual(d.removes, [3, 2, 1])
            XCTAssertEqual(d.rows, baseline)
            XCTAssertTrue(j.amends.isEmpty)
            XCTAssertEqual(j.finished, 1)
        }
    }

    func testTopologyChangeBetweenRefreshDeleteAndAddPreventsNewWrite() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4\n203.0.113.9", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        d.afterRemove = { [weak d] in d?.gateway = "192.0.2.254" }
        t.refreshResolved(try answers(["198.51.100.6"]))
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.failure, .networkChanged)
        XCTAssertEqual(d.adds.count, 2)
        XCTAssertEqual(d.removes, [1, 2])
        XCTAssertEqual(t.ownedCount, 0)
        XCTAssertEqual(j.finished, 1)
    }

    func testFailedResolutionKeepsCoverageButMalformedResultCannotWrite() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        t.refreshResolved(nil)
        XCTAssertEqual(t.state, .active)
        XCTAssertEqual(t.ownedCount, 1)
        XCTAssertTrue(d.removes.isEmpty)
        let invalid = try IPv4CIDR("203.0.113.0/24")
        t.refreshResolved(.init(lines: [], sources: [:], destinations: [invalid], truncated: false))
        XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.failure, .invalidState)
        XCTAssertTrue(j.amends.isEmpty)
        XCTAssertEqual(d.adds.count, 1)
        XCTAssertEqual(d.removes, [1])
    }

    func testCapacityRefillsFromCommittedRoutesWhenAnAnswerDisappears() throws {
        let d = try Driver(), j = Journal()
        let fixed = (1...6).map { "198.51.100.\($0 * 2)" }
        let a = "203.0.113.1", b = "203.0.113.3", c = "203.0.113.5"
        let t = try sustained((fixed + [a]).joined(separator: "\n"), [a + "/32"], d, j)
        t.start(consent: true)
        t.refreshResolved(try answers([c, b, a]))
        XCTAssertTrue(t.refreshTruncated)
        XCTAssertEqual(t.ownedCount, 8)
        XCTAssertEqual(d.adds.last, try route(b + "/32"))
        t.refreshResolved(try answers([b, c]))
        XCTAssertFalse(t.refreshTruncated)
        XCTAssertEqual(d.adds.last, try route(c + "/32"))
        XCTAssertEqual(t.ownedCount, 8)
        XCTAssertEqual(d.removes, [7])
        t.refreshResolved(try answers([c, b]))
        XCTAssertEqual(d.adds.count, 9)
        XCTAssertEqual(j.amends.count, 2)
        t.stop()
        XCTAssertEqual(t.state, .closed)
        XCTAssertTrue(d.live.isEmpty)
    }

    func testPartialCoalescedAnswerDoesNotCreateAnotherReceiptOrRemoveStaticCoverage() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4\n198.51.100.5\n203.0.113.8/31", ["198.51.100.4/31"], d, j)
        t.start(consent: true)
        for answersNow in [["198.51.100.5", "203.0.113.8"], ["198.51.100.4", "198.51.100.5"]] {
            t.refreshResolved(try answers(answersNow))
            XCTAssertEqual(t.state, .active)
            XCTAssertEqual(d.adds.count, 2)
            XCTAssertTrue(d.removes.isEmpty)
        }
        t.refreshResolved(try answers(["203.0.113.10"]))
        XCTAssertEqual(d.removes, [1])
        XCTAssertEqual(t.ownedCount, 2)
        t.stop()
        XCTAssertTrue(d.live.isEmpty)
    }

    func testBorrowedHostNeverBecomesOwnedAndConflictAbortsBeforeAmend() throws {
        for flags in ["UGHS", "UGHIS", "UH"] {
            let target = try IPv4CIDR("203.0.113.9/32")
            var rows = try snapshot().routes
            let borrowed = ExternalRoute(destination: target, gateway: "192.0.2.1",
                                         interface: flags == "UH" ? "utun42" : "en7", flags: flags)
            rows.insert(borrowed)
            let base = try snapshot(rows: rows), d = try Driver(base), j = Journal()
            let p = try ExternalLeasePlan.prepare(rules: "198.51.100.4", observation: base,
                                                   uptime: 101, clock: 10, controlledLifetime: true)
            let t = ExternalLeaseTransaction(plan: p, driver: d, journal: j, now: { 11 }, uptime: { 101 },
                                             refreshableDestinations: [p.additions[0].destination])
            t.start(consent: true)
            t.refreshResolved(try answers(["203.0.113.7", "203.0.113.9"]))
            if flags == "UGHS" {
                XCTAssertEqual(t.state, .active)
                XCTAssertEqual(t.ownedCount, 1)
                XCTAssertEqual(d.adds.last, try route("203.0.113.7/32"))
            } else {
                XCTAssertEqual(t.state, .closed)
                XCTAssertEqual(d.adds.count, 1)
                XCTAssertTrue(j.amends.isEmpty)
            }
            t.stop()
            XCTAssertTrue(d.rows.contains(borrowed))
        }
    }

    func testRefreshRejectsWholeProtectedBatchBeforeFirstAddition() throws {
        for ip in ["10.8.0.53", "10.8.0.2", "192.0.2.5", "192.0.2.9", "198.18.0.1", "127.0.0.1"] {
            let d = try Driver(), j = Journal()
            let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
            t.start(consent: true)
            t.refreshRoutes(add: [try route("203.0.113.9/32"), try route(ip + "/32")], remove: [])
            XCTAssertEqual(t.state, .closed, ip)
            XCTAssertEqual(d.adds.count, 1, ip)
            XCTAssertTrue(j.amends.isEmpty)
            XCTAssertEqual(t.ownedCount, 0)
        }
    }

    func testSustainedRefreshAddsAndRemovesOnlyOwnedRefreshableRoutes() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        XCTAssertEqual(t.state, .active)
        t.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [try IPv4CIDR("198.51.100.4/32")])
        XCTAssertEqual(t.state, .active); XCTAssertNil(t.failure)
        XCTAssertEqual(t.ownedCount, 1)
        XCTAssertEqual(d.removes, [1]); XCTAssertEqual(d.adds.count, 2)
        XCTAssertEqual(j.amends, [[try route("203.0.113.9/32")]])
        XCTAssertEqual(j.events.suffix(5), ["0:willRemove", "0:removeReadback", "0:willAdd", "0:addAcknowledged", "0:addReadback"])
        t.poll()
        XCTAssertEqual(t.state, .active) // Snapshot comparison accounts for the refreshed owned row.
        t.stop()
        XCTAssertEqual(t.state, .closed); XCTAssertEqual(d.removes, [1, 2]); XCTAssertEqual(j.finished, 1)
    }
    func testRefreshNeverRemovesStaticRuleDestinations() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4", [], d, j) // Static rule: not refreshable.
        t.start(consent: true)
        t.refreshRoutes(add: [], remove: [try IPv4CIDR("198.51.100.4/32")])
        XCTAssertEqual(t.failure, .invalidState)
        XCTAssertEqual(t.state, .closed) // Fail-closed: the session ends rather than touching it.
        XCTAssertEqual(d.removes, [1])   // Only stop()'s owned cleanup ran.
        XCTAssertTrue(j.amends.isEmpty)
    }
    func testRefreshAddRejectionTerminatesAndRollsBack() throws {
        let d = try Driver(), j = Journal(); d.rejectAt = 2
        let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        t.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [])
        XCTAssertEqual(t.failure, .routeRejected); XCTAssertEqual(t.state, .closed)
        XCTAssertEqual(t.ownedCount, 0); XCTAssertEqual(d.removes, [1])
        XCTAssertEqual(j.amends.count, 1); XCTAssertEqual(j.finished, 1)
    }
    func testRefreshAmendFailureKeepsMarkerAndRequiresRecovery() throws {
        let d = try Driver(), j = Journal(); j.amendFails = true
        let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        t.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [])
        XCTAssertEqual(t.failure, .journalFailed); XCTAssertEqual(t.state, .recoveryRequired)
        XCTAssertEqual(d.removes, [1]); XCTAssertEqual(j.finished, 0)
    }
    func testLimitedTrialAndInactiveSessionsNeverRefresh() throws {
        let d = try Driver(), j = Journal()
        let trial = session(try plan(), d, j) // controlledLifetime = false
        trial.start(consent: true)
        trial.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [])
        XCTAssertEqual(d.adds.count, 1); XCTAssertTrue(j.amends.isEmpty); XCTAssertEqual(trial.state, .active)
        trial.stop()
        let idle = try sustained("198.51.100.4", ["198.51.100.4/32"], try Driver(), Journal())
        idle.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [])
        XCTAssertEqual(idle.state, .idle)
    }
    func testRefreshBeyondTheFixedExecutionBudgetIsRejectedBeforeWrites() throws {
        let d = try Driver(), j = Journal()
        let t = try sustained("198.51.100.4", ["198.51.100.4/32"], d, j)
        t.start(consent: true)
        let fitting = try (1...7).map { try route("203.0.113.\($0)/32") }
        t.refreshRoutes(add: fitting, remove: [])
        XCTAssertEqual(t.state, .active); XCTAssertEqual(t.ownedCount, 8)
        XCTAssertEqual(j.amends.last?.count, 8)
        t.refreshRoutes(add: [try route("203.0.113.9/32")], remove: [])
        XCTAssertEqual(t.failure, .limit); XCTAssertEqual(t.state, .closed) // Intended set > 8: no ADD happened.
        XCTAssertEqual(d.adds.count, 8)
    }
}

final class ExternalLeaseJournalTests: XCTestCase {
    private func temporary(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("external-journal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) } // This test's synthetic directory ONLY.
        try body(directory.appendingPathComponent("journal"))
    }
    func testTrialMarkerAndLockStayPrivateAndNamesCannotBeMixed() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid(), trial: true)
            let p = try ExternalLeasePlan.interfaceTrial(observation: snapshot(), uptime: 101, clock: 10, sample: .upper)
            XCTAssertEqual(p.additions.map { $0.destination.description }, ["223.5.5.5/32"])
            try j.begin(session: UUID(), routes: p.additions)
            XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid(), trial: true))
            XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid()))
            for name in ["active", "lease.lock"] {
                let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
                XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
            }
            try j.finish()
        }
    }

    func testNewDirectoryIgnoresTheUmaskButAnExistingOneIsNeverRepaired() throws {
        func mode(_ url: URL) throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        for mask: mode_t in [0o000, 0o022, 0o027, 0o077] {
            let previous = umask(mask)
            defer { umask(previous) }
            for trial in [false, true] {
                try temporary { dir in
                    // Both opens: the one that creates the directory and a later one.
                    for _ in 0..<2 {
                        let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid(), trial: trial)
                        XCTAssertTrue(try j.auditCandidates().isEmpty)
                        XCTAssertEqual(try mode(dir), trial ? 0o711 : 0o700)
                        XCTAssertEqual(try mode(dir.appendingPathComponent("lease.lock")), 0o600)
                    }
                }
                for wrong: mode_t in [trial ? 0o700 : 0o711, 0o755, 0o777] {
                    try temporary { dir in
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                        XCTAssertEqual(chmod(dir.path, wrong), 0)
                        XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid(), trial: trial))
                        XCTAssertEqual(try mode(dir), Int(wrong))
                        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
                    }
                }
            }
        }
    }

    func testWriteAheadAndCleanClose() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            try j.begin(session: UUID(), routes: plan().additions); try j.record("willAdd", index: 0)
            let file = dir.appendingPathComponent("active")
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)); try j.finish()
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("lease.lock").path))
        }
    }
    func testAmendReplacesMarkerAtomicallyAndStaysWritable() throws {
        try temporary { dir in
            let first = try plan().additions
            let second = try plan("203.0.113.4\n203.0.113.100").additions
            XCTAssertEqual(second.count, 2)
            do {
                let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
                try j.begin(session: UUID(), routes: first)
                XCTAssertThrowsError(try j.amend(routes: []))
                XCTAssertThrowsError(try j.amend(routes: first + second + first + second + first + second)) // 9 > 8
                try j.amend(routes: second)
                try j.record("willAdd", index: 1) // Indices refer to the amended route list.
                try j.finish()
                XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("active").path))
            }
        }
    }
    func testAmendedMarkerIsWhatRecoveryAudits() throws {
        try temporary { dir in
            let first = try plan().additions
            let second = try plan("203.0.113.4").additions
            do {
                let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
                try j.begin(session: UUID(), routes: first)
                // A stale temp from a crashed amend is owned by this directory; replaced, never adopted.
                try Data("stale".utf8).write(to: dir.appendingPathComponent("active.amend"))
                try j.amend(routes: second)
            }
            let next = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            XCTAssertEqual(try next.auditCandidates(), second)
            XCTAssertThrowsError(try next.clearAuditedAbsence(routes: first, observation: snapshot(), uptime: 101))
            try next.clearAuditedAbsence(routes: second, observation: snapshot(), uptime: 101)
        }
    }
    func testAmendWithoutSessionIsRejected() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            XCTAssertThrowsError(try j.amend(routes: plan().additions))
        }
    }
    func testAbsentMarkerAuditsAsZeroWithoutGrantingClearAuthority() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            XCTAssertEqual(try j.auditCandidates(), [])
            XCTAssertThrowsError(try j.clearAuditedAbsence(routes: [], observation: snapshot(), uptime: 101))
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("active").path))
        }
    }
    func testConcurrentWriterRejectedWithoutDeletingLock() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            try withExtendedLifetime(j) { XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid())) }
        }
    }
    func testAbandonedIntentBlocksWritesAndIsOnlyAudited() throws {
        try temporary { dir in
            let routes = try plan().additions
            do { let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); try j.begin(session: UUID(), routes: routes) }
            do {
                let next = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
                XCTAssertThrowsError(try next.begin(session: UUID(), routes: routes))
                XCTAssertEqual(try next.auditCandidates(), routes)
                let present = try snapshot(rows: snapshot().routes.union([row(routes[0])]))
                XCTAssertThrowsError(try next.clearAuditedAbsence(routes: routes, observation: present, uptime: 101))
                try next.clearAuditedAbsence(routes: routes, observation: snapshot(), uptime: 101)
            }
        }
    }
    func testAuditCannotSubstituteOtherCandidates() throws {
        try temporary { dir in
            let routes = try plan().additions
            do { let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); try j.begin(session: UUID(), routes: routes) }
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); _ = try j.auditCandidates()
            XCTAssertThrowsError(try j.clearAuditedAbsence(routes: plan("203.0.113.4").additions, observation: snapshot(), uptime: 101))
        }
    }
    func testMoreSpecificOrScopedResidueBlocksMarkerClear() throws {
        try temporary { dir in
            let routes = try plan("198.51.100.0/24").additions
            do { let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); try j.begin(session: UUID(), routes: routes) }
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); _ = try j.auditCandidates()
            let extra = try ExternalRoute(destination: IPv4CIDR("198.51.100.5/32"), gateway: "192.0.2.1", interface: "en7", flags: "UGHSI")
            let observed = try snapshot(rows: snapshot().routes.union([extra]))
            XCTAssertThrowsError(try j.clearAuditedAbsence(routes: routes, observation: observed, uptime: 101))
        }
    }
    func testSymlinkDirectoryAndWidePermissionsRejected() throws {
        try temporary { dir in
            let other = dir.deletingLastPathComponent().appendingPathComponent("other")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            XCTAssertEqual(symlink(other.path, dir.path), 0)
            XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid()))
            try FileManager.default.removeItem(at: dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            XCTAssertEqual(chmod(dir.path, 0o755), 0)
            XCTAssertThrowsError(try ExternalLeaseFileJournal(directory: dir, owner: getuid()))
        }
    }
    func testExistingMarkerCannotBeOverwrittenOrSymlinkRead() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid())
            let outside = dir.deletingLastPathComponent().appendingPathComponent("untouched")
            try Data("sentinel".utf8).write(to: outside)
            XCTAssertEqual(symlink(outside.path, dir.appendingPathComponent("active").path), 0)
            XCTAssertThrowsError(try j.begin(session: UUID(), routes: plan().additions))
            XCTAssertThrowsError(try j.auditCandidates())
            XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "sentinel")
        }
    }
    func testMalformedOrOversizedMarkerIsNotAdopted() throws {
        for contents in [Data("{}\n".utf8), Data(repeating: 65, count: 16385)] {
            try temporary { dir in
                do { let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); try j.begin(session: UUID(), routes: plan().additions) }
                let file = dir.appendingPathComponent("active"); try contents.write(to: file)
                XCTAssertEqual(chmod(file.path, 0o600), 0)
                let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); XCTAssertThrowsError(try j.auditCandidates())
            }
        }
    }
    func testMarkerNameReplacementIsNotUnlinked() throws {
        try temporary { dir in
            let j = try ExternalLeaseFileJournal(directory: dir, owner: getuid()); try j.begin(session: UUID(), routes: plan().additions)
            let file = dir.appendingPathComponent("active")
            try FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("previous"))
            try Data("foreign".utf8).write(to: file); XCTAssertEqual(chmod(file.path, 0o600), 0)
            XCTAssertThrowsError(try j.finish()); XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "foreign")
        }
    }
}
