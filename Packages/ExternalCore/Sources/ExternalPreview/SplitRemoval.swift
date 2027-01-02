// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import ExternalCore
import ProviderConfiguration
import SwiftUI

/// What this app keeps for the current user of the Mac. Nothing else in these places is
/// touched, and the original VPN files that the user imported are not among them.
@MainActor
struct SplitData {
    static let prefix = "io.github.xiaodou997.VPNSplitter."
    var folders: [URL]
    var defaults: UserDefaults
    /// The preferences of this app inside `defaults`.
    var domain: String

    /// A folder for the lists or the open part of the connections. A build that cannot change
    /// anything has its own: a look at it must not move or change what the installed app saved.
    static func folder(_ name: String, product: Bool = ApplicationSplit.available) -> URL? {
        guard getuid() != 0, geteuid() == getuid() else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(prefix + (product ? "" : "Preview.") + name, isDirectory: true)
    }
    static func lists(product: Bool = ApplicationSplit.available) -> URL? { folder("ExternalProfiles", product: product) }
    static func drafts(product: Bool = ApplicationSplit.available) -> URL? { folder("ConnectionDrafts", product: product) }

    static func current() -> Self? {
        guard let id = Bundle.main.bundleIdentifier, let lists = lists(), let drafts = drafts() else { return nil }
        let base = lists.deletingLastPathComponent()
        return .init(folders: [lists, drafts] + ManagedAppFolder.names(id).map { base.appendingPathComponent($0, isDirectory: true) },
                     defaults: .standard, domain: id)
    }

    /// `files` holds the keys and passwords. They go first.
    func remove(_ files: ManagedConfigurationFiles?) async throws {
        try await files?.removeAll()
        for folder in folders {
            var info = stat()
            guard lstat(folder.path, &info) == 0 else {
                guard errno == ENOENT else { throw SplitRemoval.Failure.data }
                continue
            }
            // A folder of ours as we made it. Never what a link points to.
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), folder.lastPathComponent.hasPrefix(Self.prefix) else {
                throw SplitRemoval.Failure.data
            }
            do { try FileManager.default.removeItem(at: folder) } catch { throw SplitRemoval.Failure.data }
        }
        defaults.removePersistentDomain(forName: domain)
    }
}

/// Takes the app out of this Mac, one part after another (ADR-DIST-UNINST-01). A part that
/// is already gone counts as removed, so a removal that stopped half way can be repeated.
@MainActor
final class SplitRemoval: ObservableObject {
    enum Step: CaseIterable { case session, configurations, networkExtension, service, data }
    enum State: Equatable { case waiting, running, done, afterRestart, kept, failed(String) }
    enum Phase { case idle, running, stopped, finished }
    enum Failure: Error { case stillOn, routes, data, guardConfiguration }

    /// True from a part that is gone only after a restart.
    typealias Work = @MainActor (Step) async throws -> Bool

    @Published private(set) var phase = Phase.idle
    @Published private(set) var states: [Step: State] = [:]
    private let work: Work

    init(_ work: @escaping Work) { self.work = work }

    /// Nothing may be switched on, or saved, while parts go away and after they are gone.
    var locked: Bool { phase == .running || phase == .finished }
    var needsRestart: Bool { states.values.contains(.afterRestart) }
    var keepsData: Bool { states[.data] == .kept }

    func start(erasing: Bool) {
        guard !locked else { return }
        states = Dictionary(uniqueKeysWithValues: Step.allCases.map { ($0, .waiting) })
        if !erasing { states[.data] = .kept }
        phase = .running
        Task {
            var complete = true
            for step in Step.allCases where states[step] == .waiting {
                // What cannot be undone comes last, and only when nothing else is left.
                if step == .data, !complete { break }
                states[step] = .running
                do { states[step] = try await work(step) ? .afterRestart : .done }
                catch {
                    complete = false
                    states[step] = .failed(Self.message(step, error))
                    // Without a confirmed end the service is still needed. A refusal is an answer.
                    if step == .session || error as? Failure == .guardConfiguration || error as? ApplicationSplitFailure == .cancelled { break }
                }
            }
            phase = complete ? .finished : .stopped
        }
    }
    /// Back to the question, for instance to decide again about the data.
    func reset() {
        guard phase == .stopped else { return }
        phase = .idle; states = [:]
    }

    static func message(_ step: Step, _ error: any Error) -> String {
        switch (step, error) {
        case (_, ManagedTransferError.busy): L("另一个 VPN Splitter 正在运行。请先退出它，再重试。")
        case (.session, Failure.stillOn): L("还没有停下来。请等一会儿再重试。")
        case (.session, Failure.routes), (.session, ApplicationSplitFailure.leftover): L("还不能确认临时设置已经撤销，所以后面的都没有动。请重启这台 Mac 再重试。")
        case (.session, _): L("还不能确认临时设置已经撤销，所以后面的都没有动。\(SiteSplit.message(error))")
        case (.configurations, Failure.guardConfiguration): L("未确认过滤配置已移除。已保留扩展和清单，请在断线保护中重试。")
        case (.configurations, _): L("没有移除成功。请重试，或在「系统设置 → VPN」里移除名称带 VPN Splitter 的配置。")
        case (.networkExtension, ApplicationSplitFailure.cancelled): L("你取消了系统的确认，后面的都没有动。")
        case (.networkExtension, ApplicationSplitFailure.restricted): L("这台 Mac 的系统策略不允许移除它。请联系管理员。")
        case (.networkExtension, _): L("macOS 没有移除它。请重试，或在「\(ApplicationSplit.extensionSettingsPath)」里关闭 VPN Splitter。")
        case (.service, _): L("没有移除成功。请重试，或在「系统设置 → 通用 → 登录项与扩展」里关闭 VPN Splitter。")
        case (.data, _): L("没有删完。请解锁这台 Mac，再重试。")
        }
    }
}

extension SplitRemoval {
    /// The parts of the product. `patience` is counted in tenths of a second.
    convenience init(split: ApplicationSplit, sites: SiteSplit, power: SplitSwitch, tunnel: ManagedConnection,
                     connections: ConnectionLibrary, login: LoginStart, alerts: StopAlerts, data: SplitData?, protection: SplitGuard? = nil, patience: Int = 900) {
        self.init { step in
            switch step {
            case .session:
                if power.state == .recovery { power.recover() } else { power.turnOff() }
                tunnel.stop(); alerts.clear()
                @MainActor func quiet() -> Bool {
                    let parts = power.parts
                    return !tunnel.locked && (power.state == .off || power.state == .recovery) && (!parts.locked || parts.recovery) &&
                        split.phase != .authorizing && !split.changingService && !split.checkingExtension
                }
                for _ in 0..<patience where !quiet() { try await Task.sleep(for: .milliseconds(100)) }
                guard quiet() else { throw Failure.stillOn }
                try await split.routes.audit()
                guard split.routes.isClean else { throw Failure.routes }
            case .configurations:
                do { try await protection?.uninstall() } catch { throw Failure.guardConfiguration }
                // Each has its own; one that fails does not keep the other.
                var failure: (any Error)?
                do { try await split.removeConfiguration() } catch { failure = error }
                do { try await tunnel.removeConfiguration() } catch { failure = failure ?? error }
                if let failure { throw failure }
            case .networkExtension: return try await split.removeExtension()
            case .service:
                // The app goes away, so nothing may open it at the next login.
                let failure = Result { try login.remove() }
                try await split.removeService()
                try failure.get()
            case .data:
                guard let data, !tunnel.enabled || connections.files != nil else { throw Failure.data }
                try await data.remove(connections.files)
            }
            return false
        }
    }
}

struct SplitRemovalSheet: View {
    @ObservedObject var removal: SplitRemoval
    let offersConnections: Bool
    @State private var erases = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "trash", title: title)
            if removal.phase == .idle {
                Text("会先关闭分流和 VPN 连接，再从这台 Mac 移除下面这些。原来的 VPN 应用和它的设置不受影响。")
                    .foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            SplitPanel {
                ForEach(steps, id: \.self) { step in
                    if step != steps.first { Divider().padding(.leading, 14) }
                    row(step)
                }
                if removal.phase == .idle {
                    Divider()
                    SplitSettingsRow(title: offersConnections ? L("同时删除清单、连接和密码") : L("同时删除清单"), detail: erases
                        ? L("删除后不能恢复。\(offersConnections ? L("你的 .ovpn 和 .conf 原文件不受影响。") : "")") : L("现在会保留，重新安装后可以继续使用。")) {
                        Toggle(isOn: $erases) { EmptyView() }.toggleStyle(SplitSwitchStyle()).accessibilityLabel("同时删除保存的内容")
                    }
                }
            }
            if let note { Text(note).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                buttons
            }
        }.padding(24).frame(width: 480).interactiveDismissDisabled(removal.locked)
    }

    private var title: String {
        switch removal.phase {
        case .idle: L("卸载 VPN Splitter")
        case .running: L("正在卸载")
        case .stopped: L("还有没移除的部分")
        case .finished: L("已卸载")
        }
    }
    private var steps: [SplitRemoval.Step] {
        removal.phase == .idle ? [.configurations, .networkExtension, .service] : SplitRemoval.Step.allCases
    }
    private var note: String? {
        switch removal.phase {
        case .idle: L("网络扩展和后台服务由这台 Mac 的所有用户共用，会一起移除。")
        case .running: nil
        case .stopped: L("已经移除的不用再处理。")
        case .finished: L("最后一步：把「应用程序」里的 VPN Splitter 拖到废纸篓。") + (removal.needsRestart ? L("重启这台 Mac 后，网络扩展才会完全移除。") : "") +
            (removal.keepsData ? L("清单\(offersConnections ? L("、连接和密码") : "")还保留着，重新安装后可以继续使用。") : "")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch removal.phase {
        case .idle:
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(erases ? L("卸载并删除") : L("卸载"), role: .destructive) { removal.start(erasing: erases) }
        case .running: ProgressView().controlSize(.small)
        case .stopped:
            Button("关闭") { dismiss(); removal.reset() }.keyboardShortcut(.cancelAction)
            Button("重试") { removal.start(erasing: !removal.keepsData) }.buttonStyle(SplitPrimaryStyle())
        case .finished:
            Button("在访达中显示并退出") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                NSApplication.shared.terminate(nil)
            }.buttonStyle(SplitPrimaryStyle())
        }
    }

    private func row(_ step: SplitRemoval.Step) -> some View {
        let (name, detail) = words(step), state = removal.states[step]
        var text = detail, attention = false
        if case .failed(let reason) = state { text = reason; attention = true } else if removal.phase != .idle, state != .running { text = "" }
        return SplitSettingsRow(title: name, detail: text) {
            switch state {
            case nil: EmptyView()
            case .waiting: Text(removal.phase == .stopped ? L("没有动") : L("等待")).foregroundStyle(SplitStyle.muted)
            case .running: ProgressView().controlSize(.small)
            case .done: Label(step == .session ? L("已关闭") : step == .data ? L("已删除") : L("已移除"), systemImage: "checkmark").foregroundStyle(SplitStyle.mint)
            case .afterRestart: Text("重启后移除").foregroundStyle(SplitStyle.amber)
            case .kept: Text("保留").foregroundStyle(SplitStyle.muted)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(SplitStyle.amber).accessibilityLabel("没有移除")
            }
        }.accessibilityElement(children: .combine).accessibilityHint(attention ? L("需要处理") : "")
    }
    private func words(_ step: SplitRemoval.Step) -> (String, String) {
        switch step {
        case .session: (L("分流和 VPN 连接"), L("正在关闭，并确认临时设置已经撤销。"))
        case .configurations: (L("系统里的 VPN 配置"), L("只移除 VPN Splitter 自己创建的。"))
        case .networkExtension: (L("网络扩展"), L("macOS 会要求输入密码。"))
        case .service: (L("后台服务和登录项"), L("开启期间用来添加临时设置的部分，以及登录时自动打开。"))
        case .data: (offersConnections ? L("清单、连接和密码") : L("清单"), L("正在删除。"))
        }
    }
}
#endif
