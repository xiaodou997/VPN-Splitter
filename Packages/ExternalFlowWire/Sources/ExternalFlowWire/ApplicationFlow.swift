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
        public init(identifier: String, code: Data) {
            self.identifier = identifier
            self.code = code
        }
    }
    public let applications: [Identity]
    public let interfaceIndex: UInt32

    public let chromeHelperCode: Data?
    public init(applications: [Identity], interfaceIndex: UInt32, chromeHelperCode: Data? = nil) {
        self.chromeHelperCode = chromeHelperCode
        self.applications = applications
        self.interfaceIndex = interfaceIndex
    }

    public func validated() throws -> Self {
        guard interfaceIndex > 0, interfaceIndex <= Int32.max,
              (1...ExternalFlowRulesWire.maxRules).contains(applications.count),
              Set(applications.map(\.identifier)).count == applications.count,
              applications.allSatisfy({ $0.code.count == 20 && !$0.identifier.isEmpty &&
                !$0.identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") }) else {
            throw ApplicationFlowError.invalid
        }
        guard identity(for: Self.chromeHelper) == nil else { throw ApplicationFlowError.invalid }
        if let chrome = identity(for: Self.chrome) {
            guard let chromeHelperCode, chromeHelperCode.count == 20, chromeHelperCode != chrome.code else {
                throw ApplicationFlowError.invalid
            }
        } else if chromeHelperCode != nil { throw ApplicationFlowError.invalid }
        _ = try rules.validated()
        return self
    }

    public var rules: ExternalFlowRulesWire {
        .init(profileName: "Applications", rules: applications.enumerated().map { index, item in
            .init(kind: .application, target: "Application \(index + 1)", applicationIdentifier: item.identifier)
        })
    }

    /// Authenticate the actual source first. Only the validated Chrome
    /// companion may map to a different user-selected signing identity.
    public func binding(for identifier: String) -> (source: Identity, owner: String)? {
        if identifier == Self.chromeHelper {
            guard let code = chromeHelperCode, identity(for: Self.chrome) != nil else { return nil }
            return (.init(identifier: identifier, code: code), Self.chrome)
        }
        guard let source = identity(for: identifier) else { return nil }
        return (source, source.identifier)
    }

    public func identity(for identifier: String) -> Identity? {
        applications.first { $0.identifier == identifier }
    }
}

public struct ApplicationFlowRequest: Codable, Sendable {
    public static let preference = "VPNSplitterApplicationsV2"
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
