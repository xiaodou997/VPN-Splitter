// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import SystemConfiguration

extension Notification.Name {
    static let splitNetworkChanged = Self("VPNSplitter.NetworkChanged")
}

/// Subscription only. Changes are coalesced, never polled, and never authorize
/// a mutation. Each capture still goes through the bounded snapshot reader.
@MainActor
final class ExternalNetworkEvents: ObservableObject {
    private var store: SCDynamicStore?
    private var pending: Task<Void, Never>?

    @discardableResult
    func subscribe() -> Bool {
        if store != nil { return true }
        guard let source = SCDynamicStoreCreate(nil, "VPN Splitter" as CFString, { _, _, _ in
            NotificationCenter.default.post(name: .splitNetworkChanged, object: nil)
        }, nil) else { return false }
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
        let patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Interface/[^/]+/IPv4",
                        "State:/Network/Service/[^/]+/DNS"]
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
