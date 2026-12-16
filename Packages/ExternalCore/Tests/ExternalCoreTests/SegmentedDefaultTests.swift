// SPDX-License-Identifier: MIT
import XCTest
import PolicyCore
@testable import ExternalCore

final class SegmentedDefaultTests: XCTestCase {
    private let hop = "198.18.8.2"
    private let physical = "192.0.2.1"
    private func route(_ cidr: String, _ gateway: String, _ interface: String, _ flags: String,
                       expired: Bool = false) throws -> ExternalRoute {
        try .init(destination: IPv4CIDR(cidr), gateway: gateway, interface: interface, flags: flags, isExpired: expired)
    }

    /// Independent fixture: bisect only the prefixes containing an excluded /24.
    private func partition(excluding holes: [IPv4CIDR]) throws -> [IPv4CIDR] {
        var result: [IPv4CIDR] = []
        func visit(_ network: IPv4CIDR) throws {
            guard holes.contains(where: { network.contains($0.networkAddress) }) else {
                result.append(network)
                return
            }
            if network.prefixLength == 24 { return }
            let next = network.networkAddress.rawValue + UInt32(network.addressCount / 2)
            try visit(IPv4CIDR(address: network.networkAddress, prefixLength: network.prefixLength + 1))
            try visit(IPv4CIDR(address: IPv4Address(rawValue: next), prefixLength: network.prefixLength + 1))
        }
        for length in 1...8 {
            try visit(IPv4CIDR(address: IPv4Address(rawValue: 1 << (32 - length)), prefixLength: length))
        }
        return result
    }

    private func sample(holes: [String] = ["10.0.0.0/24"],
                        change: (inout Set<ExternalRoute>, inout [ExternalInterface]) throws -> Void = { _, _ in }) throws -> ExternalObservation {
        let gaps = try holes.map(IPv4CIDR.init)
        let lan = try IPv4CIDR("192.0.2.0/24")
        var links: [ExternalInterface] = try [
            .init(name: "en7", isUp: true, isTunnelCandidate: false, addresses: [IPv4Address("192.0.2.5")],
                  linkIndex: 7, networks: [lan]),
            .init(name: "utun42", isUp: true, isTunnelCandidate: true, addresses: [IPv4Address(hop)])
        ]
        var rows: Set<ExternalRoute> = try [
            route("0.0.0.0/0", physical, "en7", "UGScg"),
            route(lan.description, "link#7", "en7", "UCS", expired: true),
            route("169.254.0.0/16", "link#7", "en7", "UCS", expired: true),
            route("224.0.0.0/4", "link#7", "en7", "UmCS", expired: true),
            route("127.0.0.0/8", "127.0.0.1", "lo0", "UCS"),
            route(hop + "/32", hop, "utun42", "UH")
        ]
        for (offset, gap) in gaps.enumerated() {
            let number = 10 + offset
            let name = "bridge\(offset)"
            links.append(.init(name: name, isUp: true, isTunnelCandidate: false,
                               addresses: [IPv4Address(rawValue: gap.networkAddress.rawValue + 2)],
                               linkIndex: UInt32(number), networks: [gap]))
            rows.insert(try route(gap.description, "link#\(number)", name, "UC", expired: true))
            rows.insert(try route("0.0.0.0/0", "link#\(number)", name, "UCSIg", expired: true))
        }
        for segment in try partition(excluding: gaps) {
            rows.insert(try route(segment.description, hop, "utun42", "UGSc"))
        }
        try change(&rows, &links)
        return try .init(capturedAtUptime: 100, interfaces: links,
                         physicalPaths: [.init(service: "test", interface: "en7", gateway: IPv4Address(physical), networks: [lan])],
                         routes: rows, observedDNSServers: [IPv4Address("203.0.113.53")])
    }

    private func checkRejected(_ observation: ExternalObservation, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ExternalPlanner.topology(observation, now: 101), file: file, line: line)
        XCTAssertThrowsError(try ExternalPlanner.preview("203.0.113.9", observation: observation, now: 101), file: file, line: line)
        XCTAssertFalse(ExternalWatchdogTracker.classify(observation).supportsFlowGuard, file: file, line: line)
    }

    func testCompletePartitionAndOneLocalGapAllowOnlyReviewedTargets() throws {
        for holes in [[], ["10.0.0.0/24"]] {
            let observed = try sample(holes: holes)
            let preview = try ExternalPlanner.preview("64.0.0.8\n203.0.113.7", observation: observed, now: 101)
            XCTAssertEqual(preview.topology.pattern, .segmentedDefault)
            XCTAssertEqual(preview.proposals.count, 2)
            XCTAssertTrue(preview.proposals.allSatisfy { $0.disposition == .wouldAdd && $0.gateway.description == physical })
            XCTAssertFalse(preview.canApply)
            let health = ExternalWatchdogTracker.classify(observed)
            guard case .online(let topology) = health else { return XCTFail("missing candidate") }
            XCTAssertEqual(topology.pattern, .segmentedDefault)
            XCTAssertFalse(health.supportsFlowGuard)
            XCTAssertEqual(try ExternalPlanner.reviewDomainHosts([IPv4CIDR("203.0.113.7/32")], observation: observed,
                                                                 now: 101).count, 1)
        }
    }

    func testRemovingAnySegmentOrReplacingItWithAnIneligibleRowFails() throws {
        let segments = try sample().routes.filter { $0.flags == "UGSc" }
        XCTAssertEqual(segments.count, 26)
        for segment in segments {
            checkRejected(try sample { rows, _ in rows.remove(segment) })
        }
        for flags in ["UGScI", "UGScB", "UGScR", "UGScW", "UGSc2", "UGScD", "UGSc"] {
            checkRejected(try sample { rows, _ in
                rows.remove(try route("64.0.0.0/2", hop, "utun42", "UGSc"))
                rows.insert(try route("64.0.0.0/2", hop, "utun42", flags, expired: flags == "UGSc"))
            })
        }
    }

    func testForeignOrOverlappingRoutesCannotCompleteCoverage() throws {
        for item in try [
            route("64.0.0.0/3", hop, "utun42", "UGSc"),
            route("64.0.0.0/2", physical, "en7", "UGSc"),
            route("10.0.1.0/24", physical, "en7", "UGSc"),
            route("64.0.0.0/2", "link#7", "en7", "UC"),
            route("64.0.0.0/2", "10.9.0.1", "utun42", "UGSc"),
            route("0.0.0.0/0", "10.9.0.1", "utun42", "UGSc")
        ] {
            checkRejected(try sample { rows, _ in rows.insert(item) })
        }
        checkRejected(try sample { rows, _ in
            rows.remove(try route("64.0.0.0/2", hop, "utun42", "UGSc"))
            rows.insert(try route("64.0.0.0/2", "10.9.0.1", "utun42", "UGSc"))
        })
        checkRejected(try sample { rows, _ in rows.remove(try route("0.0.0.0/0", physical, "en7", "UGScg")) })
    }

    func testPublicAndMultipleHolesRejectedEvenWithLinkEvidence() throws {
        checkRejected(try sample(holes: ["64.1.2.0/24"]))
        checkRejected(try sample(holes: ["10.0.0.0/24", "10.0.2.0/24"]))
    }

    func testGapRequiresOneLiveInterfaceMatchingIndexAddressMaskAndParent() throws {
        for (up, address, mask, index) in [(false, "10.0.0.2", 24, 10), (true, "10.0.0.0", 24, 10),
                                           (true, "10.0.0.255", 24, 10), (true, "10.0.1.2", 24, 10),
                                           (true, "10.0.0.2", 23, 10), (true, "10.0.0.2", 24, 11)] {
            checkRejected(try sample { _, links in
                links[2] = try .init(name: "bridge0", isUp: up, isTunnelCandidate: false, addresses: [IPv4Address(address)],
                                     linkIndex: UInt32(index), networks: [IPv4CIDR("10.0.0.0/\(mask)")])
            })
        }
        checkRejected(try sample { _, links in
            links.append(try .init(name: "en9", isUp: true, isTunnelCandidate: false, addresses: [IPv4Address("10.0.0.3")]))
        })
        for flags in ["", "UCI", "UCR", "UCB", "UCW", "UCG"] {
            checkRejected(try sample { rows, _ in
                rows.remove(try route("10.0.0.0/24", "link#10", "bridge0", "UC", expired: true))
                if !flags.isEmpty { rows.insert(try route("10.0.0.0/24", "link#10", "bridge0", flags)) }
            })
        }
    }

    func testWholeBatchAndDNSRefreshRejectUncoveredOrProtectedTargets() throws {
        let observed = try sample()
        for ip in ["0.0.0.1", "10.0.0.7", "198.18.0.1", "198.19.255.255", "203.0.113.53", "192.0.2.7"] {
            XCTAssertThrowsError(try ExternalPlanner.preview("203.0.113.7\n" + ip, observation: observed, now: 101))
            XCTAssertThrowsError(try ExternalPlanner.reviewDomainHosts([IPv4CIDR(ip + "/32")], observation: observed, now: 101))
        }
        XCTAssertThrowsError(try ExternalPlanner.preview("198.16.0.0/14", observation: observed, now: 101))
        let borrowed = try sample { rows, _ in rows.insert(try route("203.0.113.7/32", physical, "en7", "UGHS")) }
        XCTAssertEqual(try ExternalPlanner.preview("203.0.113.7", observation: borrowed, now: 101).proposals.first?.disposition,
                       .alreadyDirectNoOwnership)
        let scoped = try sample { rows, _ in rows.insert(try route("203.0.113.7/32", physical, "en7", "UGHWI")) }
        XCTAssertThrowsError(try ExternalPlanner.preview("203.0.113.7", observation: scoped, now: 101))
    }
}
