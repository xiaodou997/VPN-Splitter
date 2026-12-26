// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore
import XCTest
@testable import ProviderConfiguration

private func question(_ name: String, _ kind: UInt8 = 1, id: UInt16 = 0x1234, extra: [UInt8] = []) -> Data {
    var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
    for label in name.split(separator: ".") { bytes.append(UInt8(label.utf8.count)); bytes += label.utf8 }
    return Data(bytes + [0, 0, kind, 0, 1] + extra)
}

final class NameQueryTests: XCTestCase {
    func testOrdinaryQuestionsAndNothingElse() throws {
        let query = try XCTUnwrap(NameQuery(question("WwW.Example.com")))
        XCTAssertEqual(query.name, "www.example.com"); XCTAssertEqual(query.kind, .ipv4); XCTAssertEqual(query.id, 0x1234)
        XCTAssertEqual([28, 65, 64, 16, 33].map { NameQuery(question("a.b", $0))?.kind }, [.ipv6, .service, .service, .other, .other])
        let whole = question("a.example.com")
        for length in 0..<whole.count { XCTAssertNil(NameQuery(whole.prefix(length)), "\(length)") }
        var changed = [UInt8](whole)
        for (place, value) in [(2, UInt8(0x80)), (2, 0x10), (5, 2), (7, 1), (whole.count - 1, 3), (12, 0xC0), (12, 0)] {
            let old = changed[place]; changed[place] = value
            XCTAssertNil(NameQuery(Data(changed)), "\(place)"); changed[place] = old
        }
        XCTAssertNil(NameQuery(question("a b.example.com"))); XCTAssertNil(NameQuery(question("ä.example.com")))
        XCTAssertNotNil(NameQuery(question("_ldap._tcp.example.com", 33)))
        XCTAssertNil(NameQuery(question("a.b") + Data(repeating: 0, count: 1_300)))
        // Every single byte may be anything.
        for place in whole.indices { for value in [UInt8(0), 1, 63, 64, 128, 192, 255] { changed[place] = value; _ = NameQuery(Data(changed)) }; changed[place] = whole[place] }
    }

    func testAnswersCanBeReadAgain() throws {
        let addresses = ManagedSiteAddresses(ipv4: [IPv4Address(rawValue: 0xC6336401), IPv4Address(rawValue: 0xC6336402)], ipv6: [try IPv6Address("2001:db8::1")])
        for (kind, family) in [(UInt8(1), ManagedDNSMessage.Family.ipv4), (28, .ipv6)] {
            let query = try XCTUnwrap(NameQuery(question("A.example.com", kind)))
            let found: ManagedSiteAddresses = family == .ipv4 ? .init(ipv4: addresses.ipv4) : .init(ipv6: addresses.ipv6)
            XCTAssertEqual(ManagedDNSMessage.reply(query.answer(addresses), to: "a.example.com", family, id: 0x1234), .addresses(found))
            XCTAssertEqual(ManagedDNSMessage.reply(query.answer(.init()), to: "a.example.com", family, id: 0x1234), .addresses(.init()))
            XCTAssertEqual(ManagedDNSMessage.reply(query.failure, to: "a.example.com", family, id: 0x1234), .refused)
            XCTAssertEqual(ManagedDNSMessage.reply(query.refusal, to: "a.example.com", family, id: 0x1234), .refused)
            XCTAssertTrue(query.matches(query.answer(addresses))); XCTAssertFalse(query.matches(query.message))
        }
        let service = try XCTUnwrap(NameQuery(question("a.example.com", 65)))
        XCTAssertEqual([UInt8](service.answer(addresses))[6...7], [0, 0]) // Nothing that somebody else named.
        XCTAssertEqual([UInt8](service.truncated)[2] & 2, 2)
        let other = try XCTUnwrap(NameQuery(question("b.example.com", 65)))
        XCTAssertFalse(service.matches(other.answer(.init())))
        // What came after the question stays out of the reply.
        let long = try XCTUnwrap(NameQuery(question("a.example.com", 1, extra: [1, 2, 3])))
        XCTAssertEqual(long.failure.count, question("a.example.com").count)
    }

    /// An independent packet: `Packet` below adds the checksums itself.
    private func packet(_ content: Data, to server: [UInt8] = [10, 8, 0, 1], port: UInt8 = 53, flags: UInt8 = 0x40, version: UInt8 = 0x45, kind: UInt8 = 17) -> Data {
        let total = 28 + content.count, udp = 8 + content.count
        return Data([version, 0, UInt8(total >> 8), UInt8(total & 255), 0, 1, flags, 0, 64, kind, 0, 0, 10, 8, 0, 2] + server +
                    [0xD4, 0x31, 0, port, UInt8(udp >> 8), UInt8(udp & 255), 0, 0]) + content
    }
    private func sum(_ bytes: [UInt8]) -> Int {
        var bytes = bytes; if bytes.count % 2 == 1 { bytes.append(0) }
        var sum = stride(from: 0, to: bytes.count, by: 2).reduce(0) { $0 + Int(bytes[$1]) << 8 + Int(bytes[$1 + 1]) }
        while sum > 0xffff { sum = sum & 0xffff + sum >> 16 }
        return sum
    }
    func testQuestionsInPacketsAndTheWayBack() throws {
        let servers = [IPv4Address(rawValue: 0x0A080001)], content = question("www.example.com")
        let query = try XCTUnwrap(TunnelNameQuery(packet(content), servers: servers))
        XCTAssertEqual(query.query.name, "www.example.com")
        for other in [packet(content, to: [10, 8, 0, 3]), packet(content, port: 54), packet(content, flags: 0x20), packet(content, version: 0x65),
                      packet(content, version: 0x4F), packet(content, kind: 6), packet(content).dropLast(), packet(content) + Data([0]), packet(content.dropLast())] {
            XCTAssertNil(TunnelNameQuery(Data(other), servers: servers))
        }
        for reply in [query.query.failure, query.query.answer(.init(ipv4: [IPv4Address(rawValue: 0xC6336401)]))] {
            let bytes = [UInt8](query.packet(reply, mtu: 1280))
            XCTAssertEqual(bytes.count, reply.count + 28); XCTAssertEqual(sum(Array(bytes[..<20])), 0xffff)
            XCTAssertEqual(Array(bytes[12..<20]), [10, 8, 0, 1, 10, 8, 0, 2]); XCTAssertEqual(Array(bytes[20..<24]), [0, 53, 0xD4, 0x31])
            XCTAssertEqual(sum(Array(bytes[12..<20]) + [0, 17] + Array(bytes[24..<26]) + Array(bytes[20...])), 0xffff)
            XCTAssertEqual(Data(bytes[28...]), reply)
        }
        XCTAssertEqual(query.packet(Data(count: 1_300), mtu: 1280).dropFirst(28), query.query.truncated)
    }
}

@MainActor
final class NameDeskTests: XCTestCase {
    private actor World {
        var asked: [String] = [], forwarded = 0
        func ask(_ name: String) async -> NameAnswer {
            asked.append(name)
            try? await Task.sleep(for: .milliseconds(30))
            switch name {
            case "silent.example.com": return .init()
            case "half.example.com": return .init(ipv4: [IPv4Address(rawValue: 1)])
            case "none.example.com": return .init(ipv4: [], ipv6: [])
            default: return .init(ipv4: [IPv4Address(rawValue: 1), IPv4Address(rawValue: 2)], ipv6: [])
            }
        }
        func forward(_ query: NameQuery) -> Data? { forwarded += 1; return query.name == "mail.example.com" ? Data([7]) : nil }
    }

    func testOneArrangementForEverybodyWhoAsks() async throws {
        let world = World()
        var arranged: [String] = []
        let desk = NameDesk(["example.com"], ask: { await world.ask($0) }, forward: { await world.forward($0) }) { name, found in
            arranged.append(name)
            try? await Task.sleep(for: .milliseconds(10))
            return .init(ipv4: [found.ipv4.min()!])
        }
        func reply(_ name: String, _ kind: UInt8 = 1, id: UInt16 = 9) async throws -> Data { await desk.reply(to: try XCTUnwrap(NameQuery(question(name, kind, id: id)))) }
        async let first = reply("www.example.com"), second = reply("WWW.example.com", 28), third = reply("www.example.com", id: 10)
        let (a, b, c) = try await (first, second, third)
        XCTAssertEqual(ManagedDNSMessage.reply(a, to: "www.example.com", .ipv4, id: 9), .addresses(.init(ipv4: [IPv4Address(rawValue: 1)])))
        XCTAssertEqual(ManagedDNSMessage.reply(b, to: "www.example.com", .ipv6, id: 9), .addresses(.init()))
        XCTAssertEqual(ManagedDNSMessage.reply(c, to: "www.example.com", .ipv4, id: 10), .addresses(.init(ipv4: [IPv4Address(rawValue: 1)])))
        XCTAssertEqual(arranged, ["www.example.com"])

        let silent = try await reply("silent.example.com"), half = try await reply("half.example.com", 28), none = try await reply("none.example.com")
        XCTAssertEqual(silent[3] & 15, 2); XCTAssertEqual(half[3] & 15, 2); XCTAssertEqual(none[3] & 15, 0)
        let foreign = try await reply("example.org"), service = try await reply("www.example.com", 65)
        XCTAssertEqual(foreign[3] & 15, 5); XCTAssertEqual(service[3] & 15, 0); XCTAssertEqual(service[7], 0)
        let mail = try await reply("mail.example.com", 15), text = try await reply("other.example.com", 16)
        XCTAssertEqual(mail, Data([7])); XCTAssertEqual(text[3] & 15, 2)
        let asked = await world.asked, forwarded = await world.forwarded
        XCTAssertEqual(asked, ["www.example.com", "silent.example.com", "half.example.com", "none.example.com"]); XCTAssertEqual(forwarded, 2)
        XCTAssertEqual(arranged, ["www.example.com", "half.example.com"])
    }
}

#if os(macOS)
final class SystemResolversTests: XCTestCase {
    func testTheServerTheSystemWouldAsk() {
        let own = NameServer("127.0.0.1", port: 5000)
        func service(_ servers: [String], _ domains: [String]? = nil, orders: [Int]? = nil, port: Int? = nil) -> [String: Any] {
            var value: [String: Any] = ["ServerAddresses": servers]
            value["SupplementalMatchDomains"] = domains; value["SupplementalMatchOrders"] = orders; value["ServerPort"] = port
            return value
        }
        let global = service(["192.0.2.1", "192.0.2.2"])
        let ours = service(["127.0.0.1"], ["example.com"], port: 5000), plain = service(["192.0.2.9"])
        func hosts(_ name: String, _ services: [[String: Any]], _ global: [String: Any]?) -> [String] {
            SystemResolvers.choose(name, global: global, services: services, own: own).map(\.host)
        }
        XCTAssertEqual(hosts("www.example.com", [ours, plain], global), ["192.0.2.1", "192.0.2.2"])
        let company = service(["10.0.0.1"], ["corp.example.com", "example.org"]), vpn = service(["10.8.0.1"], [""], orders: [100])
        XCTAssertEqual(hosts("git.corp.example.com", [ours, company, vpn], global), ["10.0.0.1"])
        XCTAssertEqual(hosts("www.example.com", [ours, company, vpn], global), ["10.8.0.1"])
        XCTAssertEqual(hosts("www.example.com", [service(["10.9.0.1"], [""]), vpn], global), ["10.8.0.1"]) // The lower order first.
        XCTAssertEqual(hosts("www.example.com", [ours], ours), []); XCTAssertEqual(hosts("www.example.com", [], nil), [])
        // Another program on this Mac may answer on a port of its own.
        XCTAssertEqual(SystemResolvers.choose("a.example.com", global: service(["127.0.0.1"], port: 5353), services: [ours], own: own), [.init("127.0.0.1", port: 5353)])
    }
}
#endif
