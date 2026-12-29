// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// The websites and addresses of one profile that should not use the original VPN
/// (ADR-EX-RULE-03). Rules only name targets; a gateway or interface never comes
/// from here. A name stands for itself, one with `*.` for everything below it as well.
public struct ExternalSites: Equatable, Sendable {
    public static let maximumRoutes = 64
    public static let maximumNames = 32
    /// The widest network accepted for one rule.
    public static let widestPrefix = 24

    public enum Problem: Error, Equatable, Sendable {
        case none, tooWide(String), tooMany, tooManyWildcards
        case unanswered(String), virtualAddress(String), privateAddress(String)
        case refused(String, ExternalError)

        public var message: String {
            switch self {
            case .none: NSLocalizedString("没有已打开的网站或 IP 规则。", comment: "")
            case .tooWide(let target): String(format: NSLocalizedString("网段 %@ 太大。每条最多一个 /24 网段（256 个地址），请拆成更小的网段。", comment: ""), String(describing: target))
            case .tooMany: NSLocalizedString("已打开的网站和 IP 太多。最多同时使用 32 个网站，网站和 IP 合计 64 个。请先关掉一些。", comment: "")
            case .tooManyWildcards: String(format: NSLocalizedString("以 *. 开头的项目最多同时打开 %@ 个。请先关掉一些。", comment: ""), String(describing: Wildcard.maximum))
            case .unanswered(let name): String(format: NSLocalizedString("没有查到「%@」的 IPv4 地址。请检查域名和网络，或先停用这条规则。", comment: ""), String(describing: name))
            case .virtualAddress(let name): String(format: NSLocalizedString("原 VPN 为「%@」返回了虚拟地址，无法按网站直连。请改填 IP，或在原 VPN 中关闭虚拟 DNS（fake-ip）。", comment: ""), String(describing: name))
            case .privateAddress(let name): String(format: NSLocalizedString("「%@」解析到内网地址，不能直连。请先停用这条规则。", comment: ""), String(describing: name))
            case .refused(let target, let reason):
                switch reason {
                case .protectedRange: String(format: NSLocalizedString("「%@」包含本机、局域网或系统正在使用的 DNS 地址，不能添加直连。请先停用这条规则。", comment: ""), String(describing: target))
                case .existingRouteConflict, .scopedRouteConflict: String(format: NSLocalizedString("「%@」与系统里已有的路由冲突，没有改动它。请先停用这条规则。", comment: ""), String(describing: target))
                default: String(format: NSLocalizedString("「%@」暂时不能直连。%@", comment: ""), String(describing: target), String(describing: reason.message))
                }
            }
        }
    }

    public let blocks: [IPv4CIDR]
    public let names: [String]
    /// Without their `*.`. What they stand for is only known once a program asks (ADR-RULE-WILD-01).
    public let wildcards: [String]

    /// Enabled rules only. Applications and regions are a separate part of the session and are skipped here.
    public init(_ rules: [ExternalSavedRule]) throws {
        var blocks: Set<IPv4CIDR> = [], names: [String] = [], wildcards: [String] = []
        for rule in rules where rule.enabled {
            switch rule.kind {
            case .application, .region, .ipCIDR6: continue
            case .domainKeyword: throw ExternalProfileError.invalidRules
            case .domainSuffix:
                guard SplitList.accepts(rule) else { throw ExternalProfileError.invalidRules }
                if !wildcards.contains(rule.target) { wildcards.append(rule.target) }
            case .ipCIDR:
                guard let block = Self.block(rule) else { throw ExternalProfileError.invalidRules }
                guard block.prefixLength >= Self.widestPrefix else { throw Problem.tooWide(rule.target) }
                blocks.insert(block)
            case .domain:
                guard let name = Self.name(rule) else { throw ExternalProfileError.invalidRules }
                if !names.contains(name) { names.append(name) }
            }
        }
        // Two CIDRs are either disjoint or nested. A nested one adds nothing.
        self.blocks = blocks.filter { inner in
            !blocks.contains { $0 != inner && $0.contains(inner.networkAddress) && $0.prefixLength < inner.prefixLength }
        }.sorted()
        self.names = names; self.wildcards = wildcards
        guard !self.blocks.isEmpty || !names.isEmpty || !wildcards.isEmpty else { throw Problem.none }
        guard wildcards.count <= Wildcard.maximum else { throw Problem.tooManyWildcards }
        guard names.count <= Self.maximumNames, self.blocks.count + names.count <= Self.maximumRoutes else { throw Problem.tooMany }
    }

    public static func block(_ rule: ExternalSavedRule) -> IPv4CIDR? {
        rule.kind == .ipCIDR ? try? IPv4CIDR(rule.target.contains("/") ? rule.target : rule.target + "/32") : nil
    }
    public static func name(_ rule: ExternalSavedRule) -> String? {
        rule.kind == .domain ? ExternalSavedRule.normalizedDomainValue(rule.target, suffix: false) : nil
    }
}

/// The addresses of a session: what is written, and what its names currently stand for.
public struct ExternalSiteAnswers: Sendable {
    public static let interval: TimeInterval = NameAnswerLimits.interval
    public static let retention: TimeInterval = NameAnswerLimits.retention
    public static let perName = NameAnswerLimits.perName

    /// One reviewed set of targets. `direct` ones already leave through the physical
    /// interface; they need no route and are not owned by the session.
    public struct Choice: Equatable, Sendable {
        public var routes: [IPv4CIDR] = []
        public var direct: Set<IPv4CIDR> = []
        public var addresses: [String: [IPv4Address]] = [:]
        /// Addresses left on the VPN because the session is full.
        public var omitted = 0
        /// Given for names below wildcards, and leaving directly now.
        public var wild: Set<IPv4Address> = []
        /// How many such names each wildcard currently stands for.
        public var wildNames: [String: Int] = [:]
        public init() {}
    }

    public let sites: ExternalSites
    private var seen = NameAnswers<IPv4Address>()
    private var wild = WildcardAnswers<IPv4Address>()

    public init(_ sites: ExternalSites) { self.sites = sites }

    /// A failed or useless answer carries no new information and changes nothing.
    public mutating func record(_ name: String, _ answer: [IPv4Address], at now: TimeInterval) throws {
        let usable = Set(answer.filter(ExternalPlanner.publicApplicationHost))
        guard !usable.isEmpty else {
            if answer.isEmpty { throw ExternalSites.Problem.unanswered(name) }
            throw answer.contains(where: ExternalPlanner.isUnroutableForDirect)
                ? ExternalSites.Problem.virtualAddress(name) : .privateAddress(name)
        }
        seen.record(name, usable, at: now)
    }

    /// What a program gets for a name below a wildcard, before it is certain that it can be used.
    /// Empty when nothing of it could ever leave directly.
    public mutating func give(_ name: String, _ answer: Set<IPv4Address>, at now: TimeInterval) -> [IPv4Address] {
        wild.record(name, answer.filter(ExternalPlanner.publicApplicationHost), at: now)
    }

    public func gave(_ name: String) -> Bool { wild.knows(name) }

    /// Fill the session: every written address first, then the newest address of each
    /// name, then the next one of each, so that no name takes another's only place.
    /// A written address that cannot be used is an error. Of a name's answers only the
    /// unusable ones are left out, and it is an error only when none remains.
    public func choose(ipv6Only: Set<String> = [], review: ([IPv4CIDR]) throws -> [Result<ExternalRouteProposal, ExternalError>]) throws -> Choice {
        var choice = Choice()
        for (block, verdict) in zip(sites.blocks, try review(sites.blocks)) {
            switch verdict {
            case .success(let proposal) where proposal.disposition == .alreadyDirectNoOwnership: choice.direct.insert(block)
            case .success: choice.routes.append(block)
            case .failure(let reason): throw ExternalSites.Problem.refused(block.shortText, reason)
            }
        }
        var queues: [(name: String, addresses: [IPv4Address])] = []
        for name in sites.names {
            let ranked = seen.addresses(name) ?? []
            if ranked.isEmpty, ipv6Only.contains(name) { choice.addresses[name] = []; continue }
            guard !ranked.isEmpty else { throw ExternalSites.Problem.unanswered(name) }
            var usable: [IPv4Address] = [], reason: ExternalError?
            let hosts = try ranked.map { try IPv4CIDR(address: $0, prefixLength: 32) }
            for (host, verdict) in zip(hosts, try review(hosts)) {
                // Nested in a written network: covered, but not a separate conflict.
                if sites.blocks.contains(where: { $0.contains(host.networkAddress) }) { usable.append(host.networkAddress); continue }
                switch verdict {
                case .success(let proposal):
                    usable.append(host.networkAddress)
                    if proposal.disposition == .alreadyDirectNoOwnership { choice.direct.insert(host) }
                case .failure(let error): reason = reason ?? error
                }
            }
            guard !usable.isEmpty else { throw ExternalSites.Problem.refused(name, reason ?? .existingRouteConflict) }
            queues.append((name, usable))
        }
        var taken: Set<IPv4CIDR> = []
        for rank in 0..<Self.perName {
            for queue in queues where queue.addresses.indices.contains(rank) {
                let address = queue.addresses[rank], host = try IPv4CIDR(address: address, prefixLength: 32)
                let covered = taken.contains(host) || choice.direct.contains(host) ||
                    sites.blocks.contains { $0.contains(address) }
                if !covered {
                    guard sites.blocks.count + taken.count < ExternalSites.maximumRoutes else { choice.omitted += 1; continue }
                    taken.insert(host)
                }
                choice.addresses[queue.name, default: []].append(address)
            }
        }
        // These have places of their own. One that cannot be used is left to the VPN.
        let given = try wild.addresses.map { try IPv4CIDR(address: $0, prefixLength: 32) }
        for (host, verdict) in zip(given, try given.isEmpty ? [] : review(given)) {
            let address = host.networkAddress
            if !taken.contains(host), !sites.blocks.contains(where: { $0.contains(address) }) {
                guard case .success(let proposal) = verdict else { continue }
                if proposal.disposition == .alreadyDirectNoOwnership { choice.direct.insert(host) } else { taken.insert(host) }
            }
            choice.wild.insert(address)
        }
        for base in sites.wildcards {
            choice.wildNames[base] = wild.names(of: base, in: sites.wildcards).count { !$0.value.isDisjoint(with: choice.wild) }
        }
        choice.routes = (choice.routes + taken).sorted()
        return choice
    }
}

public extension IPv4CIDR {
    /// A single address without its /32, as a person writes it.
    var shortText: String { prefixLength == 32 ? networkAddress.description : description }
}
