// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import SystemConfiguration

extension Notification.Name {
    static let siteNetworkChanged = Self("VPNSplitter.SiteNetworkChanged")
    static let splitNetworkChanged = Self("VPNSplitter.NetworkChanged")
}

/// Subscription only. Changes are coalesced, never polled, and never authorize
/// a mutation. Each capture still goes through the bounded snapshot reader.
@MainActor
final class ExternalNetworkEvents: ObservableObject {
    private var store: SCDynamicStore?
    private var pending: Task<Void, Never>?

    @discardableResult
    func subscribe(site: Bool = false) -> Bool {
        if store != nil { return true }
        // A site query observes both families, independently of the IPv4 route session.
        let callback: SCDynamicStoreCallBack
        if site {
            callback = { _, _, _ in NotificationCenter.default.post(name: .siteNetworkChanged, object: nil) }
        } else {
            callback = { _, _, _ in NotificationCenter.default.post(name: .splitNetworkChanged, object: nil) }
        }
        guard let source = SCDynamicStoreCreate(nil, "VPN Splitter" as CFString, callback, nil) else { return false }
        var keys = ["State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
        var patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Interface/[^/]+/IPv4",
                        "State:/Network/Service/[^/]+/DNS"]
        if site {
            keys += ["State:/Network/Global/IPv6", "State:/Network/Global/Proxies"]
            patterns += ["State:/Network/Service/[^/]+/IPv6", "State:/Network/Interface/[^/]+/IPv6"]
        }
        guard SCDynamicStoreSetNotificationKeys(source, keys as CFArray, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(source, DispatchQueue.main) else { return false }
        store = source
        return true
    }

    func schedule(_ capture: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            capture()
        }
    }

    func stop() {
        pending?.cancel(); pending = nil
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }
}
#endif
