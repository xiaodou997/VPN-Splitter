// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Darwin
import ExternalExecution
import ExternalControl
import ExternalCore
import CExternalRoute

enum ApplicationScopeHost {
    static func run() -> Int32 {
        guard getuid() == 0, geteuid() == 0, isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { return 77 }
        er_install_stop_handlers()
        print("仅限隔离环境。授权同团队应用验证版申请最多 \(ExternalLeaseTransaction.hostLimit) 个公网 IPv4 单地址网卡路由，最长 120 秒。")
        print("其他显式绑定该网卡的连接也可能使用这些路径。不会修改 DNS 或原 VPN。")
        print("请准备独立恢复方式。30 秒内输入 APPLY 确认，Ctrl-C 请求撤销。强制退出可能残留。")
        fflush(nil)
        guard er_console_confirm() == 1 else { return 2 }
        do {
            let journal = try ExternalLeaseFileJournal.scopeTrialHost()
            guard try journal.auditCandidates().isEmpty else { throw ExternalLeaseFailure.recoveryRequired }
            print("请在 60 秒内从应用分组确认窗口开启按需网卡路由。")
            fflush(nil)
            let channel = try ScopedChannel.acceptOne { er_stop_requested() != 0 }
            let first = try channel.next { if er_stop_requested() != 0 { throw ExternalLeaseFailure.cancelled } }
            let observation = try ExternalSystemSnapshotReader().capture()
            let plan = try ExternalLeasePlan.applicationSession(observation: observation,
                uptime: ProcessInfo.processInfo.systemUptime, clock: er_continuous_seconds())
            guard first.action == .begin, first.sequence == 0, first.addresses.isEmpty, first.index > 0,
                  let link = observation.interfaces.first(where: { $0.name == plan.preview.topology.physical.interface }),
                  first.index == link.linkIndex,
                  ExternalIPv4PathProbe.source(.upper, first.index) == .unreachable else {
                throw ExternalLeaseFailure.invalidState
            }
            let driver = try NativeExternalRouteDriver(applicationTunnel: plan.preview.topology.tunnelInterface)
            let session = ExternalLeaseTransaction(plan: plan, driver: driver, journal: journal,
                now: { er_continuous_seconds() }, cancelled: { er_stop_requested() != 0 })
            session.start(consent: true)
            defer {
                session.stop()
                print(driver.diagnosticSummary)
                print("state=\(session.state.rawValue) snapshot=\(session.postObservation.rawValue)")
                if let failure = session.failure { print("failure=\(failure.rawValue)") }
            }
            try session.confirmPaths()
            try channel.acknowledge(first)
            var sequence: UInt64 = 1
            var lastPoll = ContinuousClock.now
            while session.state == .active {
                let request = try channel.next {
                    if er_stop_requested() != 0 || ContinuousClock.now - lastPoll >= .milliseconds(500) {
                        session.poll()
                        lastPoll = .now
                        guard session.state == .active else { throw ExternalLeaseFailure.expired }
                    }
                }
                guard request.session == first.session, request.index == first.index, request.sequence == sequence,
                      sequence < 2048, request.action != .begin else { throw ExternalLeaseFailure.invalidState }
                sequence += 1
                if request.action == .stop {
                    guard request.addresses.isEmpty else { throw ExternalLeaseFailure.invalidState }
                    session.stop()
                    guard session.state == .closed, session.failure == nil, session.postObservation == .unchanged else {
                        throw ExternalLeaseFailure.recoveryRequired
                    }
                    try channel.acknowledge(request)
                    return 0
                }
                if !request.addresses.isEmpty {
                    try session.requireHosts(request.addresses)
                    try session.confirmPaths()
                }
                try channel.acknowledge(request)
            }
            return 2
        } catch {
            print("按需会话未开始或已中止。请核查关闭状态及恢复标记。")
            return 2
        }
    }
}
#endif
