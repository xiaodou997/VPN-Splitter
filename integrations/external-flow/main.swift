// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import ExternalFlowProvider
#if VPN_GUARD_CANDIDATE
import GuardPrototype
#endif
#if VPNSPLITTER_PACKET_FLOW_RUNTIME
import ProviderConfiguration
#endif

// The system starts this process with room for 256 open files, fewer than the
// connections it may relay (ADR-EX-FLOW-17).
var files = rlimit()
if getrlimit(RLIMIT_NOFILE, &files) == 0, files.rlim_cur < 4_096 {
    files.rlim_cur = min(4_096, files.rlim_max)
    _ = setrlimit(RLIMIT_NOFILE, &files)
}
autoreleasepool {
    _ = ExternalTransparentProbeProvider.self // Keep provider metadata linked for Info.plist lookup.
    #if VPN_GUARD_CANDIDATE
    _ = GuardDataProvider.self
    _ = GuardPacketProvider.self
    #endif
    NEProvider.startSystemExtensionMode()
}
#if VPNSPLITTER_PACKET_FLOW_RUNTIME
// The app hands over a WireGuard configuration on this authenticated channel only.
Task { @MainActor in
    // Selected applications go around the tunnel or into it (ADR-MG-APP-01).
    ManagedTunnelPaths.changed = { path, provider in
        RelayTunnel.shared.paths = path.map {
            .init(physical: $0.physical, tunnel: provider?.virtualInterface, outside: $0.outside, ranges: $0.ranges, listed: $0.listed)
        }
    }
    do {
        #if VPN_GUARD_CANDIDATE
        ManagedExtensionRuntime.guardExchange = { GuardGate.shared.exchange($0, uid: $1) }
        #endif
        try ManagedExtensionRuntime.install()
        PacketTunnelProvider.log.notice("MANAGED_XPC_LISTENER_READY")
    } catch {
        // Selected applications still work. There is no unauthenticated fallback.
        PacketTunnelProvider.log.error("MANAGED_XPC_LISTENER_UNAVAILABLE")
    }
}
#endif
dispatchMain()
