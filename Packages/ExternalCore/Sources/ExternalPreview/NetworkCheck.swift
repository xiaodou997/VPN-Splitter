// SPDX-License-Identifier: MIT
#if os(macOS)
import Combine
import ExternalCore
import Foundation

/// One look at the network, for the settings. It only reads, and the answer is not kept.
@MainActor
final class NetworkCheck: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var message = L("看一下这台 Mac 现在怎样连接。只读取，不改动。")
    @Published private(set) var observation: ExternalObservation?
    private let reader = ExternalSystemReader()

    func start() {
        guard !busy else { return }
        busy = true; observation = nil; message = L("正在检查…")
        Task {
            defer { busy = false }
            do {
                let value = try await reader.capture()
                observation = value
                _ = try ExternalPlanner.topology(value, now: ProcessInfo.processInfo.systemUptime)
                message = L("找到了 VPN 和可以直接连接的网络。")
            } catch {
                let failure = error as? ExternalError
                message = switch failure {
                case .tunnelUnknown: L("没有找到 VPN。")
                case .tunnelAmbiguous, .physicalAmbiguous: L("同时有几条网络，不能确定用哪一条。")
                case .physicalUnknown: L("没有找到可以直接连接的网络。")
                case .unsupportedTopology: L("还不支持这个 VPN 的连接方式。")
                default: L("没有读到网络状态，请重试。") + (failure.map { "（\($0.rawValue)）" } ?? "")
                }
            }
        }
    }
}
#endif
