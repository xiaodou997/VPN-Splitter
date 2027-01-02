// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import Combine
import ExternalCore
import Foundation
@preconcurrency import NetworkExtension
import ProviderConfiguration
import SwiftUI

enum GuardRowState: Equatable {
    case none, unsupported, open, suspended, pending, blocked, ready, failed

    var symbol: String {
        switch self {
        case .none: "minus"
        case .unsupported: "nosign"
        case .open: "lock.open"
        case .suspended: "lock"
        case .pending: "clock"
        case .blocked: "lock.shield.fill"
        case .ready: "lock.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
    var color: Color {
        switch self {
        case .ready: SplitStyle.mint
        case .blocked: SplitStyle.amber
        case .failed: .red
        case .pending: SplitStyle.tint
        default: SplitStyle.muted
        }
    }
    var label: String {
        switch self {
        case .none: L("仅代理规则可上锁")
        case .unsupported: L("该条件暂不支持断线保护")
        case .open: L("未锁定，点击上锁")
        case .suspended: L("保留小锁，当前不执行保护")
        case .pending: L("等待过滤器确认")
        case .blocked: L("试用中，过滤器已确认阻断策略")
        case .ready: L("试用中，过滤器已确认隧道限制")
        case .failed: L("无法确认保护，连接可能直连")
        }
    }
}

extension ExternalSavedRule {
    var guardCandidate: Bool {
        routing?.application == nil && (kind == .ipCIDR || kind == .application && !isCommandLine)
    }
}

@MainActor
final class SplitGuard: ObservableObject {
    static let candidate = Bundle.main.object(forInfoDictionaryKey: "VPNGuardCandidate") as? Bool == true
    static var visible: Bool { candidate || !ApplicationSplit.available }
    static var native: Bool { candidate && ApplicationSplit.available }
    static let masterKey = "splitGuardMaster"
    static let autoKey = "splitGuardNewLocks"
    @Published private(set) var master: Bool
    @Published var automatic: Bool { didSet { defaults.set(automatic, forKey: Self.autoKey) } }
    @Published private(set) var stage: GuardRowState = .pending
    @Published private(set) var issue: String?
    @Published private(set) var busy = false
    private let defaults: UserDefaults
    private weak var product: SplitProduct?
    private var task: Task<Void, Never>?
    private var queued = false
    private var stopping = false
    private var acknowledged: SplitList?
    private var deadline: UInt64 = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
        master = Self.visible && defaults.bool(forKey: Self.masterKey)
        automatic = Self.visible && defaults.bool(forKey: Self.autoKey)
    }
    var list: SplitList? { product?.lists.currentList(.except, source: .app) }
    var count: Int {
        guard let list else { return 0 }
        return list.rules.filter { list.isLocked($0.id) && $0.policy(.except) == .vpn }.count
    }
    var summary: String {
        if let issue { return issue }
        if !Self.native { return L("断线保护预览 · 仅保存选择，不阻断网络") }
        if !master { return L("断线保护已关闭，保留小锁设置") }
        if count == 0 { return L("尚无已上锁的代理规则") }
        return currentStage.label
    }
    var currentStage: GuardRowState {
        if stage == .failed { return .failed }
        guard !busy, acknowledged == list else { return .pending }
        if GuardLease.now >= deadline { return .failed }
        return stage
    }
    func row(_ rule: ExternalSavedRule) -> GuardRowState {
        let locked = list?.isLocked(rule.id) == true
        if rule.policy(.except) != .vpn { return locked ? .suspended : .none }
        if !rule.guardCandidate { return locked ? .failed : .unsupported }
        if !locked { return .open }
        if !master || !Self.native { return .suspended }
        return currentStage
    }
    func attach(_ product: SplitProduct) {
        self.product = product
        guard Self.visible else { return }
        product.lists.approve = { [weak self] old, new in
            guard let self, master else { return true }
            let a = old.projected("app").except, b = new.projected("app").except
            let active = a.enabledRules.filter { a.isLocked($0.id) && $0.path(.except) == .vpn }
            guard a != b, !active.isEmpty else { return true }
            if a.id == b.id, b.rules.starts(with: a.rules), active.allSatisfy({ b.isLocked($0.id) }) { return true }
            let alert = NSAlert()
            alert.messageText = L("更改当前保护范围？")
            alert.informativeText = L("更改后部分连接可能直连。切到直连或关闭规则会保留小锁，切回代理时重新申请保护。")
            alert.addButton(withTitle: L("取消"))
            alert.addButton(withTitle: L("继续"))
            return alert.runModal() == .alertSecondButtonReturn
        }
        product.lists.autoLock = { [weak self] in self?.automatic == true }
        guard Self.native else { return }
        task = Task { [weak self, weak product] in
            while product?.lists.busy == true && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            if self?.master == true { self?.refresh() }
            else { await self?.checkLeftover() }
        }
    }

    func setMaster(_ value: Bool) {
        guard !busy, !stopping else { return }
        if value, let run = product?.current, run.source != .app {
            issue = L("试用仅支持 VPN 应用，请先断开配置文件连接。")
            return
        }
        if Self.native && !value {
            busy = true
            let old = task
            old?.cancel()
            task = Task {
                await old?.value
                defer { busy = false }
                do { try await Self.remove(); record(false); issue = nil }
                catch { fail(error) }
            }
        } else {
            record(value)
            refresh()
        }
    }
    private func record(_ on: Bool) {
        master = on
        defaults.set(on, forKey: Self.masterKey)
    }

    func refresh() {
        guard Self.native, master, !stopping else { return }
        if busy { queued = true; return }
        task?.cancel()
        let old = task
        busy = true; issue = nil; stage = .pending; acknowledged = nil
        task = Task { [weak self] in
            await old?.value
            guard let self else { return }
            let desired = list
            var config: GuardConfiguration?
            do { config = try await prepare() }
            catch { if !Task.isCancelled { fail(error) } }
            busy = false
            if queued { queued = false; refresh(); return }
            guard let config, let current = desired else { return }
            guard current == list else { fail(ExternalProfileError.staleRevision); return }
            while !Task.isCancelled && !stopping {
                do {
                    try await beat(config, current)
                } catch {
                    if !Task.isCancelled { fail(error) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
    private func fail(_ error: Error) {
        if stage == .ready || stage == .blocked { product?.alerts.tell(.guardFailed, shown: true) }
        stage = .failed; acknowledged = nil
        if let problem = error as? ApplicationIssues { issue = problem.message }
        else if let problem = error as? ApplicationSplitFailure { issue = problem.message }
        else if error is DisconnectedFilter.Failure || error as? ExternalProfileError == .invalidRules {
            issue = L("当前规则顺序或应用身份无法安全过滤，请检查前置规则。")
        } else { issue = GuardRowState.failed.label }
    }
    private static let provider = "io.github.xiaodou997.VPNSplitter.FlowProbeExtension"
    private static func read() async throws -> GuardConfiguration? {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        guard let cfg = manager.providerConfiguration else {
            guard !manager.isEnabled else { throw ApplicationSplitFailure.ownership }
            return nil
        }
        guard cfg.filterDataProviderBundleIdentifier == provider, cfg.filterPacketProviderBundleIdentifier == provider,
              cfg.filterSockets, cfg.filterPackets,
              let data = cfg.vendorConfiguration?[GuardConfiguration.key] as? Data,
              let decoded = try? GuardConfiguration.decode(data), decoded.owner == getuid() else {
            throw ApplicationSplitFailure.ownership
        }
        return decoded
    }
    private func checkLeftover() async {
        do {
            if try await Self.read() != nil, !master, !Task.isCancelled {
                issue = L("系统仍有过滤配置，请重试或移除。")
            }
        } catch { if !Task.isCancelled { fail(error) } }
    }
    private static func remove() async throws {
        guard Self.native, try await read() != nil else { return }
        try await NEFilterManager.shared().removeFromPreferences()
        guard try await read() == nil else { throw ApplicationSplitFailure.removal }
    }
    func uninstall() async throws {
        guard Self.native else { return }
        stopping = true
        task?.cancel()
        await task?.value
        do { try await Self.remove(); record(false); issue = nil }
        catch { stopping = false; fail(error); throw error }
    }
    private func prepare() async throws -> GuardConfiguration? {
        guard let product, let current = list else { throw ExternalProfileError.readFailed }
        guard product.current?.source == nil || product.current?.source == .app else { throw ApplicationSplitFailure.conflict }
        let confirmed = try await product.lists.confirmed()
        guard confirmed.projected("app").except == current else { throw ExternalProfileError.staleRevision }
        guard list == current, !Task.isCancelled else { throw ExternalProfileError.staleRevision }
        if count == 0 { try await Self.remove(); return nil }
        guard !current.enabledRules.contains(where: {
            current.isLocked($0.id) && $0.path(.except) == .vpn && !$0.guardCandidate
        }) else { throw ExternalProfileError.invalidRules }
        guard let last = current.rules.lastIndex(where: {
            current.isLocked($0.id) && $0.policy(.except) == .vpn
        }) else { throw ExternalProfileError.staleRevision }
        let prefix = SplitList(id: current.id, rules: Array(current.rules[...last]))
        let audit = try await product.inspectApplications(prefix)
        try audit.requireValid()
        var families: [UUID: [DisconnectedFilter.Identity]] = [:]
        for row in prefix.enabledRules where row.kind == .application {
            guard let id = row.applicationIdentifier, let family = audit.families[id],
                  family.builds.allSatisfy({ $0.excluded == 0 && !$0.command }) else { throw ExternalProfileError.invalidRules }
            families[row.id] = family.components.map { .init(identifier: $0.identifier, codeHash: $0.code) }
        }
        let snapshot = try DisconnectedFilter.compile(current, way: .except, masterEnabled: true, verifiedFamilies: families)
        let next = try GuardConfiguration(generation: UUID(), owner: getuid(), snapshot: snapshot)
        try Task.checkCancellation()
        if product.split.extensionStatus != .enabled { try await product.split.requireExtension {} }
        let previous = try await Self.read()
        guard list == current, master, !Task.isCancelled else { throw ExternalProfileError.staleRevision }
        let manager = NEFilterManager.shared()
        if let previous, previous.snapshot == snapshot, manager.isEnabled { return previous }
        let cfg = NEFilterProviderConfiguration()
        cfg.filterSockets = true; cfg.filterPackets = true
        cfg.filterDataProviderBundleIdentifier = Self.provider
        cfg.filterPacketProviderBundleIdentifier = Self.provider
        cfg.vendorConfiguration = [GuardConfiguration.key: try JSONEncoder().encode(next)]
        manager.providerConfiguration = cfg
        manager.localizedDescription = "VPN Splitter · Guard"
        manager.isEnabled = true
        try await manager.saveToPreferences()
        guard try await Self.read()?.generation == next.generation, manager.isEnabled else { throw ApplicationSplitFailure.approval }
        return next
    }

    private func beat(_ config: GuardConfiguration, _ current: SplitList) async throws {
        guard NEFilterManager.shared().isEnabled, product?.current?.source != .wireGuard,
              product?.current?.source != .openVPN else { throw ApplicationSplitFailure.approval }
        let sent = GuardLease.now
        let route = await Task.detached(priority: .utility) { () -> ExternalInterface? in
            guard let sample = try? ExternalSystemSnapshotReader().capture(),
                  let path = try? ExternalPlanner.topology(sample, now: ProcessInfo.processInfo.systemUptime) else { return nil }
            return sample.interfaces.first { $0.isUp && $0.isTunnelCandidate && $0.name == path.tunnelInterface && $0.linkIndex != nil }
        }.value
        try Task.checkCancellation()
        guard master, !stopping, list == current, product?.lists.busy == false else { throw ExternalProfileError.staleRevision }
        let lease = GuardLease(generation: config.generation, sequence: sent, sent: sent,
                               interface: route?.name, index: route?.linkIndex ?? 0)
        guard lease.valid(at: GuardLease.now) else { throw ApplicationSplitFailure.network }
        _ = try await ManagedXPCClient.protection(JSONEncoder().encode(lease))
        try Task.checkCancellation()
        guard lease.valid(at: GuardLease.now), list == current else { throw ApplicationSplitFailure.timeout }
        acknowledged = current
        deadline = sent + 3_000_000_000
        let until = deadline
        Task { [weak self] in
            let now = GuardLease.now
            if now < until { try? await Task.sleep(for: .nanoseconds(until - now)) }
            guard let self, master, !busy, deadline == until, acknowledged != nil,
                  GuardLease.now >= until else { return }
            fail(ApplicationSplitFailure.timeout)
        }
        issue = nil
        let prior = stage
        stage = route == nil ? .blocked : .ready
        if prior == .pending { product?.alerts.prepare() }
        if prior == .ready && stage == .blocked { product?.alerts.tell(.guardBlocked, shown: true) }
        if stage == .ready, let alerts = product?.alerts, alerts.last == .guardBlocked || alerts.last == .guardFailed { alerts.clear() }
    }
}
#endif
