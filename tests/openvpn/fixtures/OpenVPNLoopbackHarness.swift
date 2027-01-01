// SPDX-License-Identifier: MIT
// The real session and the real OpenVPN core against a real server on 127.0.0.1.
// The Mac's side of the tunnel is memory: no interface, no route, no DNS change.
import Foundation
import NetworkExtension
@testable import ProviderConfiguration

private func say(_ text: String) { print(text); fflush(stdout) }
/// A synthetic IPv4 packet with a valid header checksum.
private func packet(_ length: Int) -> Data {
    var bytes = [UInt8](repeating: 0x5A, count: length)
    bytes.replaceSubrange(0..<20, with: [0x45, 0, UInt8(length >> 8), UInt8(length & 255), 0, 1, 0, 0, 64, 17, 0, 0, 10, 8, 0, 2, 198, 51, 100, 7])
    var sum = stride(from: 0, to: 20, by: 2).reduce(UInt32(0)) { $0 + UInt32(bytes[$1]) << 8 + UInt32(bytes[$1 + 1]) }
    while sum > 0xFFFF { sum = sum & 0xFFFF + sum >> 16 }
    bytes[10] = UInt8(~sum >> 8 & 255); bytes[11] = UInt8(~sum & 255)
    return Data(bytes)
}

/// A synthetic IPv6 datagram to an address that the test server's route covers.
private let packet6 = Data([0x60, 0, 0, 0, 0, 24, 17, 64, 0xFD, 0, 0, 8] + [UInt8](repeating: 0, count: 11) + [2] +
    [0x20, 1, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [9] + [0, 7, 0, 9, 0, 24, 0x12, 0x34] + [UInt8](repeating: 0x5A, count: 16))

@main struct OpenVPNLoopbackHarness {
    @MainActor static func main() async throws {
        ManagedServerNames.become(["server.invalid": "127.0.0.1"])
        let arguments = CommandLine.arguments
        let run = try Run(Data(contentsOf: URL(fileURLWithPath: arguments[1])), username: arguments[2], password: arguments[3],
                          rules: "198.51.100.0/24")
        await wait(40) { run.result != nil }
        guard case .success = run.result else {
            say("FAILED \(run.session.reason?.rawValue ?? 0)")
            await wait { count("finishRun") == 1 }; say("FINISHED clear=\(count("clear"))"); return
        }
        say("CONNECTED handshake=\(run.authorization?.current.answered == true) \(applied())")
        func traffic() -> String { let report = run.authorization!.current; return "server=\(report.server ?? -1) sent=\(report.traffic.sent) received=\(report.traffic.received)" }
        while let line = await Task.detached(operation: { readLine() }).value {
            let words = line.split(separator: " ")
            switch words[0] {
            case "duplicate":
                let flow = run.provider.packetFlow
                await wait { flow.pendingRead }
                let before = flow.received.count
                flow.send([packet(79)], duplicate: true)
                await wait { flow.pendingRead && flow.received.count > before }
                flow.send([packet(97)])
                await wait { flow.pendingRead && flow.received.count >= before + 2 }
                precondition(flow.received.dropFirst(before).map(\.count) == [79, 97])
                say("DUPLICATE ok")
            case "send": // send <count> <length>
                let before = run.provider.packetFlow.received.count, number = Int(words[1])!, length = Int(words[2])!
                run.provider.packetFlow.send((0..<number).map { _ in packet(length) })
                await wait(15) { run.provider.packetFlow.received.count >= before + number }
                let new = run.provider.packetFlow.received.dropFirst(before)
                say("RECEIVED \(new.count) same=\(new.allSatisfy { $0.count == length })")
            case "six": // six <count>
                let before = run.provider.packetFlow.received.count, number = Int(words[1])!
                run.provider.packetFlow.send((0..<number).map { _ in packet6 })
                await wait(15) { run.provider.packetFlow.received.count >= before + number }
                let new = run.provider.packetFlow.received.dropFirst(before)
                // The refusal is ICMPv6 and holds the packet. The server's echo swaps the two addresses.
                let echo = packet6.prefix(8) + packet6[24..<40] + packet6[8..<24] + packet6[40...]
                say("RECEIVED \(new.count) refused=\(new.filter { $0[6] == 58 && $0[40] == 1 && $0.suffix(packet6.count) == packet6 }.count) same=\(new.filter { $0 == echo }.count)")
            case "short-tail": // Both families carried. Reject the first write, never retry it.
                let flow = run.provider.packetFlow
                let before = flow.received.count
                let packets = [packet(81), packet6, packet(82), packet6, packet(83), packet6, packet(84)]
                let echo6 = packet6.prefix(8) + packet6[24..<40] + packet6[8..<24] + packet6[40...]
                let expected = packets.dropFirst().map { data in
                    data == packet6 ? echo6 : data.prefix(12) + data[16..<20] + data[12..<16] + data[20...]
                }
                let bytes = UInt64(packets.reduce(0) { $0 + $1.count })
                let received = run.authorization!.current.traffic.received
                await wait { flow.pendingRead }
                flow.rejectNextWrite()
                flow.send(packets)
                await wait { flow.received.count >= before + expected.count }
                precondition(flow.received.dropFirst(before).elementsEqual(expected))
                precondition(run.authorization!.current.traffic.received == received + bytes)
                say("SHORT ok")
            case "mixed": // No IPv6 assigned. Check the bytes and order around local refusals.
                let flow = run.provider.packetFlow
                let before = flow.received.count
                let first = packet(83), last = packet(1311)
                flow.send([first, packet6, Data(), last, packet6])
                await wait { flow.received.count >= before + 4 }
                let batch = flow.received.dropFirst(before)
                let expected = [first, last].map { $0.prefix(12) + $0[16..<20] + $0[12..<16] + $0[20...] }
                precondition(batch.filter { $0[0] >> 4 == 4 } == expected)
                precondition(batch.filter { $0[6] == 58 && $0.suffix(packet6.count) == packet6 }.count == 2)
                let next = flow.received.count
                flow.send([packet6, first, packet6])
                await wait { flow.received.count >= next + 3 }
                precondition(flow.received.dropFirst(next).filter { $0[0] >> 4 == 4 } == [expected[0]])
                say("MIXED ok")
            case "traffic": say("TRAFFIC " + traffic())
            case "network":
                let resumed = count("resumed")
                ManagedUnderlayMonitor.latest!.become(.success(.init(gateway: "172.16.5.1", lan: "172.16.5.0/24")))
                await wait(25) { !run.provider.reasserting && count("resumed") > resumed }
                say("RESUMED apply=\(count("apply"))")
            case "stop", "stop-busy":
                if words[0] == "stop-busy" {
                    await wait { run.provider.packetFlow.pendingRead }
                    run.provider.packetFlow.send((0..<32).map { _ in packet(1420) })
                }
                run.stop()
                await wait(12) { count("finishRun") == 1 }
                say("FINISHED clear=\(count("clear")) cancel=\(count("cancel"))")
                return
            default: fatalError(line)
            }
        }
    }
}
