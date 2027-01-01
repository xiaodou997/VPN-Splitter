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

    /// Only for a managed tunnel or the explicit dual-stack proxy preference (ADR-EX-IP6-03).
    public static let ipv6Networks: [(first: String, prefix: Int)] = [("2000::", 3)]
    public enum Tunnel: String, Codable, Sendable {
        /// Out of the VPN that everything else uses, or into the VPN that only selected things use.
        case around, through
    }

    public struct Source: Codable, Hashable, Sendable {
        public let identifier: String
        public let code: Data
        public init(identifier: String, code: Data) {
            self.identifier = identifier
            self.code = code
        }
    }

    public enum Delivery: String, Codable, Sendable {
        case direct, system
    }

    public struct Identity: Codable, Equatable, Sendable {
        public let identifier: String
        public let sources: [Source]

        public let delivery: Delivery

        public init(identifier: String, sources: [Source], delivery: Delivery = .direct) {
            self.delivery = delivery
            self.identifier = identifier
            self.sources = sources
        }

        public init(identifier: String, code: Data) {
            self.init(identifier: identifier, sources: [.init(identifier: identifier, code: code)])
        }
    }

    /// Public addresses that already leave directly, such as the server of the other VPN.
    public struct Network: Codable, Hashable, Sendable {
        public let address: UInt32, prefix: Int
        public init(address: UInt32, prefix: Int) { self.address = address; self.prefix = prefix }
        public func contains(_ other: UInt32) -> Bool {
            (1...32).contains(prefix) && (address ^ other) >> UInt32(32 - prefix) == 0
        }
    }

    // V4 decoded every identity as DIRECT. A new required key makes both
    // mixed-version combinations fail even outside preference negotiation.
    private enum CodingKeys: String, CodingKey { case applications = "assignments", regions, interfaceIndex, scoped, resolvers, direct, tunnel, ipv6Tunnel, order }
    /// Negotiated only with the ordered proxy. The byte budget includes JSON framing.
    public let order: Data?
    public let applications: [Identity]
    public let interfaceIndex: UInt32
    public let scoped: Bool
    /// DNS servers of the system. Connections to them stay on the original path, as
    /// port 53 does, because they can have no direct route (ADR-EX-FLOW-16).
    public let resolvers: [UInt32]
    public static let resolverLimit = 16
    /// Countries and regions whose addresses count for every application (ADR-RULE-GEO-01).
    public let regions: [String]
    public static let regionLimit = 250
    /// Regions leave these alone.
    public let direct: [Network]
    public static let directLimit = 256
    /// Nil next to the VPN of another application. Otherwise the extension knows the networks
    /// itself, so the plan names none.
    public let tunnel: Tunnel?
    /// Opted-in, external only. The tunnel's interface must remain distinct from the physical one.
    public let ipv6Tunnel: UInt32?

    public init(applications: [Identity], regions: [String] = [], tunnel: Tunnel, order: Data? = nil) {
        self.order = order
        self.applications = applications; self.regions = regions; self.tunnel = tunnel; ipv6Tunnel = nil
        interfaceIndex = 0; scoped = false; resolvers = []; direct = []
    }
    public init(applications: [Identity], regions: [String] = [], interfaceIndex: UInt32, scoped: Bool = false,
                resolvers: [UInt32] = [], direct: [Network] = [], ipv6Tunnel: UInt32? = nil, order: Data? = nil) {
        self.order = order
        self.ipv6Tunnel = ipv6Tunnel
        tunnel = nil
        self.regions = regions; self.direct = direct
        self.resolvers = resolvers
        self.scoped = scoped
        self.applications = applications
        self.interfaceIndex = interfaceIndex
    }

    public func validated() throws -> Self {
        _ = try sourceIndex()
        return self
    }

    public func sourceIndex() throws -> SourceIndex {
        if let order {
            guard (1...32768).contains(order.count), applications.allSatisfy({ $0.delivery == .direct }) else {
                throw ApplicationFlowError.invalid
            }
        }
        if let ipv6Tunnel {
            guard tunnel == nil, ipv6Tunnel > 0, ipv6Tunnel != interfaceIndex, ipv6Tunnel <= Int32.max else { throw ApplicationFlowError.invalid }
        }
        let owners = Set(applications.map(\.identifier))
        guard tunnel == nil ? interfaceIndex > 0 && interfaceIndex <= Int32.max : interfaceIndex == 0 && !scoped,
              applications.count <= ExternalFlowRulesWire.maxRules, regions.count <= Self.regionLimit,
              order != nil || ipv6Tunnel != nil || !regions.isEmpty || applications.contains(where: { $0.delivery == .direct }),
              Set(regions).count == regions.count, regions.allSatisfy(RegionTable.isCode),
              direct.isEmpty || tunnel == nil && (!regions.isEmpty || order != nil), direct.count <= Self.directLimit,
              direct.allSatisfy({ (1...32).contains($0.prefix) }),
              owners.count == applications.count, owners.allSatisfy(Self.allowed),
              scoped || (!regions.isEmpty || order != nil) && tunnel == nil || resolvers.isEmpty, resolvers.count <= Self.resolverLimit,
              Set(resolvers).count == resolvers.count else {
            throw ApplicationFlowError.invalid
        }
        var table: [String: [Data: SourceMatch]] = [:]
        var count = 0
        for app in applications {
            guard (1...64).contains(app.sources.count), count + app.sources.count <= 256 else { throw ApplicationFlowError.invalid }
            for source in app.sources {
                guard Self.allowed(source.identifier), source.code.count == 20,
                      source.identifier == app.identifier || !owners.contains(source.identifier),
                      table[source.identifier]?[source.code] == nil else { throw ApplicationFlowError.invalid }
                table[source.identifier, default: [:]][source.code] = app.delivery == .direct
                    ? .verified(owner: app.identifier, slot: count) : .observed(slot: count)
                count += 1
            }
        }
        if !rules.rules.isEmpty { _ = try rules.validated() }
        return SourceIndex(table: table)
    }

    private static func allowed(_ id: String) -> Bool {
        ExternalFlowRulesWire.validIdentifier(id) && !isOwn(id)
    }

    public var sourceCount: Int { applications.reduce(0) { $0 + $1.sources.count } }
    /// What a report counts: the parts of every application, and behind them the regions.
    public var slotCount: Int { sourceCount + regions.count + (ipv6Tunnel == nil && order == nil ? 0 : 1) }

    public static func isOwn(_ identifier: String) -> Bool { identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") }

    public var rules: ExternalFlowRulesWire {
        .init(profileName: "Applications", rules: applications.filter { $0.delivery == .direct }.enumerated().map { index, item in
            .init(kind: .application, target: "Application \(index + 1)", applicationIdentifier: item.identifier)
        })
    }

    public enum SourceMatch: Equatable, Sendable {
        case unselected, unverified, observed(slot: Int), verified(owner: String, slot: Int)

        public var slot: Int? {
            switch self {
            case .observed(let slot), .verified(_, let slot): return slot
            case .unselected, .unverified: return nil
            }
        }

        /// Only direct grants can feed the relay policy. Observed flows
        /// expose their census slot and never acquire an owner for routing.
        public var owner: String? {
            if case .verified(let owner, _) = self { return owner }
            return nil
        }
    }

    public struct SourceIndex: Sendable {
        fileprivate let table: [String: [Data: SourceMatch]]
        public func match(identifier: String, code: Data) -> SourceMatch {
            guard let builds = table[identifier] else { return .unselected }
            return builds[code] ?? .unverified
        }
    }
}

/// A full, temporary set of IPv6 targets. No resolver names, passwords or app state.
public struct IPv6Destinations: Codable, Equatable, Sendable {
    public let revision: UInt64
    public let blocks: [String]
    public static let limit = 64 + 32 * 8 + 128
    public init(revision: UInt64, blocks: [String]) {
        self.revision = revision; self.blocks = blocks
    }
    func validate(after old: Self?) throws {
        guard blocks.count <= Self.limit, blocks.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 48 }),
              Set(blocks).count == blocks.count, revision < .max else { throw ApplicationFlowError.invalid }
        if let old, old != self, revision <= old.revision { throw ApplicationFlowError.wrongOrder }
    }
}

public struct ApplicationFlowRequest: Codable, Sendable {
    public let web: WebCandidates?
    public let webReference: WebCandidates.Reference?
    public var webRevision: UInt64? { web?.revision ?? webReference?.revision }
    public static let orderedPreference = "VPNSplitterApplicationsOrderV1"
    public static let orderedDualPreference = "VPNSplitterApplicationsOrderDualV1"
    public static let orderedTunnelPreference = "VPNSplitterApplicationsOrderTunnelV1"
    public static let orderedPreferences = [orderedPreference, orderedDualPreference, orderedTunnelPreference]
    // DualV1 grants destinations only. Never interpret one of its IPv4
    // application assignments as permission to relay IPv6.
    public static let ipv6Preference = "VPNSplitterApplicationsDualV2"
    public let ipv6: IPv6Destinations?
    public static let preference = "VPNSplitterApplicationsV9"
    /// In its place next to this app's own tunnel: the system has to be told about IPv6 before a plan arrives.
    public static let tunnelPreference = "VPNSplitterApplicationsTunnelV2"
    public static let maximumBytes = 65_536
    /// For the applications alone. The rest is for the regions and the networks of the plan.
    public static let applicationBytes = 32_768
    public let session: UUID
    public let sequence: UInt64
    public let plan: ApplicationFlowPlan?

    /// Together exactly the last requested batch. A refused address has no direct route.
    public let granted: [UInt32]
    public let refused: [UInt32]
    /// How long the extension may keep this message, in milliseconds, while it
    /// has nothing to ask for. Nil asks for an answer at once.
    public let hold: UInt32?
    public static let maximumHold: UInt32 = 2_000
    public init(session: UUID, sequence: UInt64, plan: ApplicationFlowPlan? = nil, granted: [UInt32] = [],
                refused: [UInt32] = [], hold: UInt32? = nil, ipv6: IPv6Destinations? = nil, web: WebCandidates? = nil,
                webReference: WebCandidates.Reference? = nil) {
        self.web = web
        self.webReference = webReference
        self.ipv6 = ipv6
        self.hold = hold
        self.refused = refused
        self.granted = granted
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
    public let webRevision: UInt64?
    /// Only advertised in the first verified web reply. Absent on older providers.
    public let supportsWebReferences: Bool?
    public let webCounts: WebCounts?
    public let ipv6Revision: UInt64?
    public let ipv6Unavailable: Bool?
    /// Subset of sourceHits, excluding region and destination slots. Not an egress test.
    public let ipv6ApplicationHits: [Int]?
    public let session: UUID
    public let sequence: UInt64
    public let report: ExternalFlowProbeReport
    public let unverifiedSources: Int
    public let sourceHits: [Int]
    /// Counts by enabled row, including pass-through decisions. Absent on older providers.
    public let orderedHits: [Int]?
    public static let failureLimit = 5
    public let stoppedForFailures: Bool
    /// Ephemeral control batch. Never include in the exported probe report.
    public let requested: [UInt32]
    public let released: [UInt32]
    public let respondingFlows: [Int]
    public init(request: ApplicationFlowRequest, report: ExternalFlowProbeReport, sourceHits: [Int],
                respondingFlows: [Int], unverifiedSources: Int = 0, stoppedForFailures: Bool = false,
                requested: [UInt32] = [], released: [UInt32] = [], ipv6Unavailable: Bool = false,
                ipv6ApplicationHits: [Int]? = nil, orderedHits: [Int]? = nil, webCounts: WebCounts? = nil,
                supportsWebReferences: Bool = false) {
        self.webCounts = webCounts
        self.supportsWebReferences = supportsWebReferences && request.sequence == 0 && request.web != nil && webCounts != nil ? true : nil
        webRevision = webCounts == nil ? nil : request.webRevision
        self.orderedHits = orderedHits
        self.ipv6ApplicationHits = ipv6ApplicationHits
        self.ipv6Unavailable = request.ipv6 == nil ? nil : ipv6Unavailable
        ipv6Revision = request.ipv6?.revision
        self.released = released
        self.requested = requested
        self.stoppedForFailures = stoppedForFailures
        self.respondingFlows = respondingFlows
        self.sourceHits = sourceHits
        self.unverifiedSources = unverifiedSources
        session = request.session
        sequence = request.sequence
        self.report = report
    }

    public func verified(for request: ApplicationFlowRequest, plan: ApplicationFlowPlan) throws -> ExternalFlowProbeReport {
        _ = try report.validated()
        guard request.web == nil || request.webReference == nil,
              supportsWebReferences == nil || (request.sequence == 0 && request.web != nil),
              request.webRevision == webRevision, (webCounts != nil) == (request.webRevision != nil),
              webCounts?.valid != false,
              (webCounts?.confirmedIPv6 != nil) == (request.webRevision != nil && request.ipv6 != nil)
        else { throw ApplicationFlowError.wrongSession }
        if let orderedHits {
            guard plan.order != nil, (1...256).contains(orderedHits.count),
                  orderedHits.allSatisfy({ (0...10_000_000).contains($0) }),
                  orderedHits.reduce(0, +) <= 10_000_000 else { throw ApplicationFlowError.invalid }
        }
        guard (plan.ipv6Tunnel != nil) == (request.ipv6 != nil), ipv6Revision == request.ipv6?.revision,
              (request.ipv6 != nil) == (ipv6Unavailable != nil),
              ipv6ApplicationHits?.count == request.ipv6.map({ _ in plan.sourceCount }),
              requested.count <= 8, Set(requested).count == requested.count,
              released.count <= 8, Set(released).count == released.count, Set(released).isDisjoint(with: requested),
              plan.scoped || (requested.isEmpty && request.granted.isEmpty && request.refused.isEmpty && released.isEmpty),
              session == request.session, sequence == request.sequence,
              request.plan == nil || request.plan == plan,
              report.rulesLoaded == plan.applications.count,
              (1...257 + ApplicationFlowPlan.regionLimit).contains(sourceHits.count), sourceHits.count == plan.slotCount,
              sourceHits.allSatisfy({ (0...10_000_000).contains($0) }),
              respondingFlows.count == sourceHits.count,
              report.rulesRejected == 0, report.format == ExternalFlowProbeReport.schema,
              (0...report.total).contains(unverifiedSources), !report.relayPaused else {
            throw ApplicationFlowError.wrongSession
        }
        var direct = 0
        var slot = 0
        for app in plan.applications {
            for _ in app.sources {
                let hits = sourceHits[slot]
                let responses = respondingFlows[slot]
                let six = ipv6ApplicationHits?[slot] ?? 0
                guard (0...hits).contains(responses), (0...hits).contains(six) else { throw ApplicationFlowError.invalid }
                if app.delivery == .direct { direct += hits }
                else if responses != 0 || six != 0 { throw ApplicationFlowError.invalid }
                slot += 1
            }
        }
        // Every program counts for a region, also one without an identity or one whose
        // connection to elsewhere is only observed.
        let selected = sourceHits[slot...].reduce(0, +)
        guard selected + direct <= report.total, zip(sourceHits, respondingFlows).dropFirst(slot).allSatisfy({ (0...$0).contains($1) }) else {
            throw ApplicationFlowError.invalid
        }
        let started = report.relayStarted + report.relayUDPStarted
        guard !stoppedForFailures || report.relayFailed + report.relayUDPFailed >= Self.failureLimit,
              direct == report.applicationMatches,
              sourceHits[..<slot].reduce(0, +) + unverifiedSources <= report.withSourceSigningIdentifier,
              respondingFlows.reduce(0, +) <= started, started <= direct + selected else {
            throw ApplicationFlowError.invalid
        }
        return report
    }
}

/// The provider never resumes a policy after a gap. ContinuousClock advances
/// during sleep. An expired lease must be replaced by a new explicit start.
public struct ApplicationFlowLease: Sendable {
    public let session: UUID
    public private(set) var plan: ApplicationFlowPlan?
    public private(set) var sources: ApplicationFlowPlan.SourceIndex?
    public private(set) var ipv6: IPv6Destinations?
    public private(set) var web: WebCandidates?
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
        let answered = request.granted + request.refused
        guard answered.count <= 8, Set(answered).count == answered.count,
              answered.isEmpty || plan?.scoped == true,
              request.hold ?? 0 <= ApplicationFlowRequest.maximumHold else { throw ApplicationFlowError.invalid }
        guard ((plan ?? request.plan)?.ipv6Tunnel != nil) == (request.ipv6 != nil) else { throw ApplicationFlowError.invalid }
        try request.ipv6?.validate(after: ipv6)
        guard let active = plan ?? request.plan,
              expected == 0 || (web != nil) == (request.webRevision != nil) else { throw ApplicationFlowError.invalid }
        if let reference = request.webReference {
            guard expected > 0, request.web == nil, let web, !web.entries.isEmpty,
                  reference == web.reference else { throw ApplicationFlowError.wrongOrder }
        } else {
            try request.web?.validate(after: web, plan: active)
        }
        if expected == 0 {
            guard let plan = request.plan else { throw ApplicationFlowError.invalid }
            sources = try plan.sourceIndex()
            self.plan = plan
        } else if request.plan != nil { throw ApplicationFlowError.invalid }
        ipv6 = request.ipv6
        if let snapshot = request.web { web = snapshot }
        expected += 1
        deadline = now.advanced(by: .seconds(10))
    }
}
