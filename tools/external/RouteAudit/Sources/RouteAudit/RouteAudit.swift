// SPDX-License-Identifier: MIT
import Darwin
import ExternalCore
import Foundation

enum Window: String {
    case changed, mismatch, equal

    static func classify(before: Set<ExternalRoute>, first: Set<ExternalRoute>,
                         second: Set<ExternalRoute>, after: Set<ExternalRoute>) -> Window {
        guard before == after else { return .changed }
        // A change inside the bracket cannot be distinguished from a bad decode
        // using these samples. Do not call it a match, even for epoch-only churn.
        return first == before && second == before ? .equal : .mismatch
    }
}

/// Text-only and in-process summaries use identical shape definitions.
/// No gateway, address, interface name or identifier crosses this boundary.
struct RowCounts: Encodable {
    let rows, halves, defaults, scoped, neighborPattern, proto2, rejectOrBlackhole, expired: Int

    init(_ input: Set<ExternalRoute>) {
        rows = input.count
        halves = input.count { !$0.scoped && $0.destination.prefixLength == 1 }
        defaults = input.count { !$0.scoped && $0.destination.prefixLength == 0 }
        scoped = input.count { $0.scoped }
        neighborPattern = input.count {
            $0.destination.prefixLength == 32 && ($0.flags == "UHLWI" || $0.flags == "UHLWIi")
        }
        proto2 = input.count { $0.flags.contains("2") }
        rejectOrBlackhole = input.count { $0.flags.contains("R") || $0.flags.contains("B") }
        expired = input.count { $0.isExpired }
    }
}

struct AuditSummary: Encodable {
    var samples = 0, equal = 0, changed = 0, mismatch = 0, epochMismatch = 0
    var failures: [String: Int] = [:]
    var maxRows = 0, maxCompactMasks = 0, maxHidden = 0
    var lastMatched: RowCounts?
    var windowsWithNeighbor = 0, windowsWithProto2 = 0, windowsWithScoped = 0
    var windowsWithRejectOrBlackhole = 0, windowsWithExpired = 0
    var topology: [String: Int] = [:]
    var nativePairP50Microseconds: Double?
    var nativePairP95Microseconds: Double?
    var fullCaptureP50Microseconds: Double?
    var fullCaptureP95Microseconds: Double?
    let productionReplacement = false
    let networkWrites = false

    mutating func countCoverage(_ table: ExternalNativeRouteTable) {
        maxRows = max(maxRows, table.rows.count)
        maxCompactMasks = max(maxCompactMasks, table.compactMasks)
        maxHidden = max(maxHidden, table.hidden)
        let counts = RowCounts(table.rows)
        lastMatched = counts
        if counts.scoped > 0 { windowsWithScoped += 1 }
        if counts.expired > 0 { windowsWithExpired += 1 }
        if counts.proto2 > 0 { windowsWithProto2 += 1 }
        if counts.rejectOrBlackhole > 0 { windowsWithRejectOrBlackhole += 1 }
        if counts.neighborPattern > 0 { windowsWithNeighbor += 1 }
    }

    mutating func run(_ count: Int) {
        var capture: [Double] = [], native: [Double] = []
        // Always the reference, never the reader under test.
        let reader = ExternalSystemSnapshotReader(source: ExternalSystemSnapshotReader.netstat)
        for _ in 0..<count {
            samples += 1
            do {
                let start = DispatchTime.now().uptimeNanoseconds
                let before = try reader.capture()
                let middle = DispatchTime.now().uptimeNanoseconds
                let first = try ExternalNativeRouteTable.read()
                let second = try ExternalNativeRouteTable.read()
                let end = DispatchTime.now().uptimeNanoseconds
                let after = try reader.capture()
                switch Window.classify(before: before.routes, first: first.rows,
                                       second: second.rows, after: after.routes) {
                case .changed: changed += 1
                case .mismatch:
                    mismatch += 1
                    let reference = ExternalRouteEpoch.rows(before.routes)
                    if ExternalRouteEpoch.rows(first.rows) != reference || ExternalRouteEpoch.rows(second.rows) != reference {
                        epochMismatch += 1
                    }
                case .equal:
                    equal += 1
                    countCoverage(first)
                    native.append(Double(end - middle) / 1000)
                    capture.append(Double(middle - start) / 1000)
                    do {
                        _ = try ExternalPlanner.topology(after, now: ProcessInfo.processInfo.systemUptime)
                        topology["recognized", default: 0] += 1
                    } catch {
                        topology[(error as? ExternalError)?.rawValue ?? "unknown", default: 0] += 1
                    }
                }
            } catch ExternalError.changedDuringRead {
                changed += 1
            } catch {
                let category = (error as? ExternalNativeRouteTable.Failure)?.rawValue ?? (error as? ExternalError)?.rawValue ?? "observation"
                failures[category, default: 0] += 1
            }
        }
        if equal > 0 {
            native.sort()
            capture.sort()
            let median = (equal - 1) / 2
            let p95 = (equal * 95 - 1) / 100
            nativePairP50Microseconds = native[median]
            nativePairP95Microseconds = native[p95]
            fullCaptureP50Microseconds = capture[median]
            fullCaptureP95Microseconds = capture[p95]
        }
    }
}

@main enum RouteAudit {
    private static func emit(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func summarizeInput() throws {
        guard isatty(STDIN_FILENO) == 0 else { throw ExternalNativeRouteTable.Failure.read }
        var input = Data()
        while let block = try FileHandle.standardInput.read(upToCount: 32_768), !block.isEmpty {
            guard block.count <= ExternalRouteTable.maximumBytes - input.count else { throw ExternalNativeRouteTable.Failure.limits }
            input.append(block)
        }
        try emit(RowCounts(ExternalRouteTable.parse(input)))
    }

    static func main() {
        let arguments = CommandLine.arguments
        guard getuid() != 0, geteuid() != 0 else { exit(77) }
        do {
            if arguments.dropFirst().elementsEqual(["--summarize-stdin"]) {
                try summarizeInput()
                return
            }
            guard arguments.count == 3, arguments[1] == "--compare",
                  let count = Int(arguments[2]), (1...200).contains(count) else {
                print("RouteAudit --compare 1...200 | --summarize-stdin")
                exit(64)
            }
            var summary = AuditSummary()
            summary.run(count)
            try emit(summary)
            if summary.equal == 0 || summary.mismatch > 0 || !summary.failures.isEmpty { exit(2) }
        } catch {
            print("audit_failed")
            exit(1)
        }
    }
}
