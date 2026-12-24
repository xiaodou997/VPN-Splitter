// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import ExternalFlowProvider
#if VPNSPLITTER_PACKET_FLOW_RUNTIME
import ProviderConfiguration
#endif

autoreleasepool {
    _ = ExternalTransparentProbeProvider.self // Keep provider metadata linked for Info.plist lookup.
    NEProvider.startSystemExtensionMode()
}
#if VPNSPLITTER_PACKET_FLOW_RUNTIME
// The app hands over a WireGuard configuration on this authenticated channel only.
Task { @MainActor in
    do {
        try ManagedExtensionRuntime.install()
        PacketTunnelProvider.log.notice("MANAGED_XPC_LISTENER_READY")
    } catch {
        // Selected applications still work. There is no unauthenticated fallback.
        PacketTunnelProvider.log.error("MANAGED_XPC_LISTENER_UNAVAILABLE")
    }
}
#endif
dispatchMain()
