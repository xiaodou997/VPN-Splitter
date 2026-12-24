// SPDX-License-Identifier: MIT
import Foundation

/// Only the opaque session ID goes into Network Extension preferences. A
/// configured or restarted proxy cannot infer a policy from the preferences.
public enum ApplicationFlowError: Error, Equatable, Sendable {
    case invalid, expired, wrongSession, wrongOrder, unavailable
}

public struct ApplicationFlowPlan: Codable, Equatable, Sendable {
    /// Partition [1, 126] and [128, 223] by aligned first octet. Excludes
    /// this-network, loopback, multicast and reserved destinations.
    public static let ipv4Networks: [(first: Int, prefix: Int)] = [
        (1, 8), (2, 7), (4, 6), (8, 5), (16, 4), (32, 3), (64, 3),
        (96, 4), (112, 5), (120, 6), (124, 7), (126, 8), (128, 2), (192, 3)
    ]

    public static let chrome = "com.google.Chrome"
    public static let chromeHelper = "com.google.Chrome.helper"

    public struct Identity: Codable, Equatable, Sendable {
        public let identifier: String
        public let code: Data
        public let helperCodes: [Data]

        public init(identifier: String, code: Data, helperCodes: [Data] = []) {
            self.identifier = identifier
            self.code = code
            self.helperCodes = helperCodes
        }

        public var valid: Bool {
            guard code.count == 20, !identifier.isEmpty, identifier != chromeHelper,
                  !identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") else { return false }
            guard identifier == chrome else { return helperCodes.isEmpty }
            return (1...2).contains(helperCodes.count) && Set(helperCodes).count == helperCodes.count &&
                helperCodes.allSatisfy { $0.count == 20 && $0 != code }
        }
    }

    public let applications: [Identity]
    public let interfaceIndex: UInt32

    public init(applications: [Identity], interfaceIndex: UInt32) {
        self.applications = applications
        self.interfaceIndex = interfaceIndex
    }

    public func validated() throws -> Self {
        guard interfaceIndex > 0, interfaceIndex <= Int32.max,
              (1...ExternalFlowRulesWire.maxRules).contains(applications.count),
              Set(applications.map(\.identifier)).count == applications.count,
              applications.allSatisfy(\.valid) else { throw ApplicationFlowError.invalid }
        _ = try rules.validated()
        return self
    }

    public var rules: ExternalFlowRulesWire {
        .init(profileName: "Applications", rules: applications.enumerated().map { index, item in
            .init(kind: .application, target: "Application \(index + 1)", applicationIdentifier: item.identifier)
        })
    }

    public enum SourceMatch: Equatable, Sendable {
        case unselected, unverified, verified(owner: String)

        public var owner: String? {
            if case .verified(let owner) = self { return owner }
            return nil
        }
    }

    /// Only a validated plan reaches the relay. The helper signing ID alone
    /// also identifies GPU binaries, so it must never grant the owner rule.
    public func match(identifier: String, code: Data) -> SourceMatch {
        let helper = identifier == Self.chromeHelper
        let owner = helper ? Self.chrome : identifier
        guard let app = applications.first(where: { $0.identifier == owner }) else { return .unselected }
        let accepted = helper ? app.helperCodes.contains(code) : app.code == code
        return accepted ? .verified(owner: owner) : .unverified
    }
}

public struct ApplicationFlowRequest: Codable, Sendable {
    public static let preference = "VPNSplitterApplicationsV3"
    public static let maximumBytes = 32_768
    public let session: UUID
    public let sequence: UInt64
    public let plan: ApplicationFlowPlan?

    public init(session: UUID, sequence: UInt64, plan: ApplicationFlowPlan? = nil) {
        self.session = session
        self.sequence = sequence
        self.plan = plan
    }

    public static func read(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw ApplicationFlowError.invalid }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

public struct ApplicationFlowReply: Codable, Sendable {
    public let session: UUID
    public let sequence: UInt64
    public let report: ExternalFlowProbeReport
    public let unverifiedSources: Int
    public init(request: ApplicationFlowRequest, report: ExternalFlowProbeReport, unverifiedSources: Int = 0) {
        self.unverifiedSources = unverifiedSources
        session = request.session
        sequence = request.sequence
        self.report = report
    }

    public func verified(for request: ApplicationFlowRequest, count: Int) throws -> ExternalFlowProbeReport {
        guard session == request.session, sequence == request.sequence,
              (1...ExternalFlowRulesWire.maxRules).contains(count), report.rulesLoaded == count,
              report.rulesRejected == 0, report.format == ExternalFlowProbeReport.schema,
              unverifiedSources >= 0, unverifiedSources <= report.total, !report.relayPaused else { throw ApplicationFlowError.wrongSession }
        return try report.validated()
    }
}

/// The provider never resumes a policy after a gap. ContinuousClock advances
/// during sleep. An expired lease must be replaced by a new explicit start.
public struct ApplicationFlowLease: Sendable {
    public let session: UUID
    public private(set) var plan: ApplicationFlowPlan?
    private var expected: UInt64 = 0
    private var deadline: ContinuousClock.Instant

    public init(session: UUID, now: ContinuousClock.Instant) {
        self.session = session
        deadline = now.advanced(by: .seconds(15))
    }

    public func expired(at now: ContinuousClock.Instant) -> Bool { now >= deadline }

    public mutating func accept(_ request: ApplicationFlowRequest, now: ContinuousClock.Instant) throws {
        guard !expired(at: now) else { throw ApplicationFlowError.expired }
        guard request.session == session else { throw ApplicationFlowError.wrongSession }
        guard request.sequence == expected, expected < .max else { throw ApplicationFlowError.wrongOrder }
        if expected == 0 {
            guard let plan = request.plan else { throw ApplicationFlowError.invalid }
            self.plan = try plan.validated()
        } else if request.plan != nil { throw ApplicationFlowError.invalid }
        expected += 1
        deadline = now.advanced(by: .seconds(10))
    }
}
