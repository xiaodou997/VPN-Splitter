// SPDX-License-Identifier: MIT
// What a program of this Mac sends to a DNS server inside the tunnel, and how it reads the reply.
import Foundation
import NetworkExtension
import PolicyCore
import ProviderConfiguration

enum Asking {
    static func packet(_ name: String, _ kind: UInt8 = 1, to server: String, id: UInt16 = 77) -> Data {
        var question = [UInt8](ManagedDNSMessage.question(name, .ipv4, id: id))
        question[question.count - 3] = kind
        let total = 28 + question.count, udp = 8 + question.count, to = server.split(separator: ".").map { UInt8($0)! }
        return Data([0x45, 0, UInt8(total >> 8), UInt8(total & 255), 0, 1, 0x40, 0, 64, 17, 0, 0, 10, 77, 0, 2] + to +
                    [0xD4, 0x31, 0, 53, UInt8(udp >> 8), UInt8(udp & 255), 0, 0] + question)
    }
    /// The replies that reached programs so far, as text.
    static func replies(_ provider: NEPacketTunnelProvider, _ name: String, _ family: ManagedDNSMessage.Family = .ipv4, id: UInt16 = 77) -> [String] {
        provider.packetFlow.received.compactMap { packet in
            switch ManagedDNSMessage.reply(Data(packet.dropFirst(28)), to: name, family, id: id) {
            case .unrelated: nil
            case .refused: "refused"
            case .addresses(let found): (found.ipv4.sorted().map(\.description) + found.ipv6.sorted().map(\.description)).joined(separator: ",")
            }
        }
    }
}
