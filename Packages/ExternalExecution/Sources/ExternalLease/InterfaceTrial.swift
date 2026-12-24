// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
import ExternalCore
import ExternalExecution
import CExternalRoute

/// An isolated foreground experiment. The GUI and XPC helper have no entry
/// point to this command. No user-supplied address, interface or executable.
enum InterfaceTrial {
    typealias Probe = ExternalIPv4PathProbe

    private struct Paths {
        let sample: Probe.Sample
        let index: UInt32
        let vpn: Set<UInt32>
        let physical: Set<UInt32>

        init(_ plan: ExternalLeasePlan, sample: Probe.Sample) throws {
            self.sample = sample
            let topology = plan.preview.topology
            guard let link = plan.baseline.interfaces.first(where: { $0.name == topology.physical.interface }),
                  let tunnel = plan.baseline.interfaces.first(where: { $0.name == topology.tunnelInterface }),
                  let index = link.linkIndex, index > 0 else { throw ExternalLeaseFailure.observationFailed }
            self.index = index
            vpn = Set(tunnel.addresses.map(\.rawValue))
            physical = Set(link.addresses.map(\.rawValue))
            guard !vpn.isEmpty, !physical.isEmpty, vpn.isDisjoint(with: physical) else {
                throw ExternalLeaseFailure.observationFailed
            }
        }

        var original: Bool {
            guard let source = Probe.source(sample, nil).address else { return false }
            return vpn.contains(source)
        }

        // Ordinary UDP connect creates a temporary /32 clone on utun. Do not
        // create it before the kernel GET validating the original VPN parent.
        var missing: Bool { Probe.source(sample, index) == .unreachable }

        var separated: Bool {
            guard original, let source = Probe.source(sample, index).address else { return false }
            return physical.contains(source)
        }
    }

    static func audit(clear: Bool) -> Int32 {
        do {
            let journal = try ExternalLeaseFileJournal.scopeTrialHost()
            let routes = try journal.auditCandidates()
            guard !routes.isEmpty else { print("scope_marker=ABSENT"); return 0 }
            let observed = try ExternalSystemSnapshotReader().capture()
            guard routes.allSatisfy({ $0.destination.prefixLength == 32 }),
                  !observed.routes.contains(where: { row in routes.contains { $0.destination == row.destination } }) else {
                print("scope_marker=PRESENT_OR_AMBIGUOUS route_writes=NONE"); return 2
            }
            if clear {
                try journal.clearAuditedAbsence(routes: routes, observation: observed,
                                                 uptime: ProcessInfo.processInfo.systemUptime)
            }
            print(clear ? "scope_marker=CLEARED_AFTER_ABSENCE" : "scope_marker=ABSENT_ROUTE")
            return 0
        } catch { print("scope_marker=UNKNOWN route_writes=NONE"); return 2 }
    }

    static func run(apply: Bool, sample: Probe.Sample) async -> Int32 {
        guard !apply || (getuid() == 0 && geteuid() == 0 && isatty(STDIN_FILENO) == 1 &&
                         isatty(STDOUT_FILENO) == 1) else { print("operator_required=true"); return 77 }
        do {
            let observed = try ExternalSystemSnapshotReader().capture()
            let plan = try ExternalLeasePlan.interfaceTrial(observation: observed,
                uptime: ProcessInfo.processInfo.systemUptime, clock: er_continuous_seconds(), sample: sample)
            let paths = try Paths(plan, sample: sample)
            let query = try NativeExternalRouteDriver(tunnel: plan.preview.topology.tunnelInterface, queryOnly: true)
            guard paths.missing, query.probe(plan.additions[0]) else {
                print(query.diagnosticSummary)
                print("scope_trial=NOT_ELIGIBLE network_settings=NOT_APPLIED")
                return 2
            }
            print("ordinary_route=VPN bound_source=ENETUNREACH target_gateway_get=PASS")
            guard apply else { print("network_settings=NOT_APPLIED traffic=NONE"); return 0 }
            let driver = try NativeExternalRouteDriver(scopedTrialTunnel: plan.preview.topology.tunnelInterface)
            er_install_stop_handlers()
            print("仅限获准的隔离环境。请先停止应用分流和其他路由操作，准备独立恢复方式。")
            print("仅临时添加物理网卡作用域的 \(sample.rawValue)/32。其他绑定同一网卡的程序也可能受到影响。")
            print("普通和绑定连接将分别与 \(sample.rawValue):443 握手，对方可见来源 IP。最长租期 15 秒。")
            print("强制退出可能残留。30 秒内输入 APPLY 确认，Ctrl-C 请求撤销。")
            fflush(nil)
            guard er_console_confirm() == 1, paths.missing, er_stop_requested() == 0 else {
                print("cancelled=BEFORE_WRITES"); return 2
            }
            let journal = try ExternalLeaseFileJournal.scopeTrialHost()
            let session = ExternalLeaseTransaction(plan: plan, driver: driver, journal: journal,
                now: { er_continuous_seconds() }, cancelled: { er_stop_requested() != 0 })
            session.start(consent: true)
            let checked = await verify(session, paths: paths)
            session.stop()
            let recovered = session.state == .closed && session.postObservation == .unchanged && paths.missing && paths.original
            print(driver.diagnosticSummary)
            print("state=\(session.state.rawValue) baseline_restored=\(recovered) public_egress=NOT_VERIFIED")
            if let failure = session.failure { print("failure=\(failure.rawValue)") }
            if let diff = session.snapshotRouteChangeShapes { print(diff) }
            if let stage = session.cleanupDiagnostic { print(stage) }
            guard recovered else { return 70 }
            return session.failure == nil ? checked : 71
        } catch {
            print("scope_trial=PREPARATION_FAILED network_settings=NOT_APPLIED")
            return 2
        }
    }

    // Exit codes keep local operator diagnostics useful without recording a
    // privileged terminal, application data or any network addresses.
    private static func verify(_ session: ExternalLeaseTransaction, paths: Paths) async -> Int32 {
        for index: UInt32? in [nil, paths.index] {
            let label = index == nil ? "ordinary" : "bound"
            let base: Int32 = index == nil ? 10 : 30
            session.poll()
            guard session.state == .active else { return 72 }
            guard paths.separated else { print("selection=FAILED"); return base + 1 }
            let allowed = index == nil ? paths.vpn : paths.physical
            let source: UInt32?
            do {
                source = try await Probe.connect443(paths.sample, boundTo: index, cancelled: { er_stop_requested() != 0 })
            } catch Probe.TCPError.socket(let code) {
                print("\(label)_tcp=FAILED errno=\(code)")
                switch code {
                case ENETUNREACH: return base + 2
                case EHOSTUNREACH: return base + 3
                case EPERM, EACCES: return base + 4
                case ECONNREFUSED: return base + 5
                case ECONNRESET: return base + 6
                case ETIMEDOUT: return base + 7
                default: return base + 8
                }
            } catch { return base + 9 }
            session.poll()
            guard session.state == .active else { return 72 }
            guard let source else { print("\(label)_tcp=UNCONFIRMED"); return base + 10 }
            guard allowed.contains(source) else { print("\(label)_tcp=WRONG_SOURCE"); return base + 11 }
            guard paths.separated else { print("selection=CHANGED"); return base + 12 }
            print(index == nil ? "ordinary_tcp=VPN_SOURCE" : "bound_tcp=PHYSICAL_SOURCE")
        }
        return 0
    }
}
#endif
