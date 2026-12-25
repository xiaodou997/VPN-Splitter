// SPDX-License-Identifier: MIT
// The real lookup and the real Network framework against a synthetic resolver on 127.0.0.1.
import Foundation
import Network
import PolicyCore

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
    static func main() async {
        let port = NWEndpoint.Port(CommandLine.arguments[1])!, interface = await loopback()
        let lookup = ManagedSiteLookup(resolvers: ["127.0.0.1"], interface: interface, port: port)
        await withTaskGroup(of: String.self) { group in
            for name in CommandLine.arguments.dropFirst(2) {
                group.addTask { name + "=" + (await lookup.addresses(name)).sorted().map(\.description).joined(separator: ",") }
            }
            for await line in group { print(line) }
        }
        // Without the tunnel's interface nothing is asked on the open network.
        let blind = ManagedSiteLookup(resolvers: ["127.0.0.1"], interface: nil, port: port)
        print("blind=" + (await blind.addresses("plain.test")).map(\.description).joined())
        // Without resolvers the system answers; this name never leaves the Mac.
        let system = ManagedSiteLookup(resolvers: [], interface: nil)
        print("localhost=" + (await system.addresses("localhost")).map(\.description).joined())
        print("pauses=" + (0..<7).map { "\(ManagedSiteLookup.pause($0, complete: false))" }.joined(separator: ",") + " \(ManagedSiteLookup.pause(0, complete: true))")
    }
}
