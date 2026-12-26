// SPDX-License-Identifier: MIT
// The real lookup and the real Network framework against a synthetic resolver on 127.0.0.1.
import Foundation
import Network
import PolicyCore
import ProviderConfiguration

@main struct SiteLookupHarness {
    static func loopback() async -> NWInterface {
        let monitor = NWPathMonitor(requiredInterfaceType: .loopback)
        return await withCheckedContinuation { done in
            monitor.pathUpdateHandler = { path in
                guard let found = path.availableInterfaces.first(where: { $0.type == .loopback }) else { fatalError("loopback") }
                monitor.cancel()
                done.resume(returning: found)
            }
            monitor.start(queue: .main)
        }
    }
    static func text(_ found: ManagedSiteLookup.Answer) -> String {
        (found.addresses.ipv4.sorted().map(\.description) + found.addresses.ipv6.sorted().map(\.description)).joined(separator: ",") + (found.complete ? "" : " open")
    }
    static func main() async {
        let server = NameServer("127.0.0.1", port: UInt16(CommandLine.arguments[1])!), interface = await loopback()
        let lookup = ManagedSiteLookup(resolvers: [server], interface: interface)
        await withTaskGroup(of: String.self) { group in
            for name in CommandLine.arguments.dropFirst(2) {
                group.addTask { name + "=" + text(await lookup.addresses(name)) }
            }
            for await line in group { print(line) }
        }
        // Without the tunnel's interface nothing is asked on the open network.
        let blind = ManagedSiteLookup(resolvers: [server], interface: nil)
        print("blind=" + text(await blind.addresses("plain.test")))
        // Without resolvers the system answers; this name never leaves the Mac.
        let system = ManagedSiteLookup(resolvers: [], interface: nil)
        print("localhost=" + text(await system.addresses("localhost")))
        print("pauses=" + (0..<7).map { "\(ManagedSiteLookup.pause($0, complete: false))" }.joined(separator: ",") + " \(ManagedSiteLookup.pause(0, complete: true))")
    }
}
