// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// The websites and addresses of one profile that should not use the original VPN
/// (ADR-EX-RULE-03). Rules only name targets; a gateway or interface never comes
/// from here. A DOMAIN-SUFFIX rule covers the written name itself, not subdomains.
public struct ExternalSites: Equatable, Sendable {
    public static let maximumRoutes = 64
    public static let maximumNames = 32
    /// The widest network accepted for one rule.
    public static let widestPrefix = 24

    public enum Problem: Error, Equatable, Sendable {
        case none, unsupported(String), tooWide(String), tooMany
        case unanswered(String), virtualAddress(String), privateAddress(String)
        case refused(String, ExternalError)

        public var message: String {
            switch self {
            case .none: "没有已打开的网站或 IP 规则。"
            case .unsupported(let target): "「\(target)」是域名关键字，无法对应到固定地址。请先停用它，或改填完整域名。"
            case .tooWide(let target): "网段 \(target) 太大。每条最多一个 /24 网段（256 个地址），请拆成更小的网段。"
            case .tooMany: "已打开的网站和 IP 太多。最多同时使用 32 个网站，网站和 IP 合计 64 个地址或网段。"
            case .unanswered(let name): "没有查到「\(name)」的 IPv4 地址。请检查域名和网络，或先停用这条规则。"
            case .virtualAddress(let name): "原 VPN 为「\(name)」返回了虚拟地址，无法按网站直连。请改填 IP，或在原 VPN 中关闭虚拟 DNS（fake-ip）。"
            case .privateAddress(let name): "「\(name)」解析到内网地址，不能直连。请先停用这条规则。"
            case .refused(let target, let reason):
                switch reason {
                case .protectedRange: "「\(target)」包含本机、局域网或系统正在使用的 DNS 地址，不能添加直连。请先停用这条规则。"
                case .existingRouteConflict, .scopedRouteConflict: "「\(target)」与系统里已有的路由冲突，没有改动它。请先停用这条规则。"
                default: "「\(target)」暂时不能直连。\(reason.message)"
                }
            }
        }
    }

    public let blocks: [IPv4CIDR]
    public let names: [String]

    /// Enabled rules only. Applications are a separate part of the session and are
    /// skipped here; a keyword has no address and is refused, never dropped.
    public init(_ rules: [ExternalSavedRule]) throws {
        var blocks: Set<IPv4CIDR> = [], names: [String] = []
        for rule in rules where rule.enabled {
            switch rule.kind {
            case .application: continue
            case .domainKeyword: throw Problem.unsupported(rule.target)
            case .ipCIDR:
                guard let block = Self.block(rule) else { throw ExternalProfileError.invalidRules }
                guard block.prefixLength >= Self.widestPrefix else { throw Problem.tooWide(rule.target) }
                blocks.insert(block)
            case .domain, .domainSuffix:
                guard let name = Self.name(rule) else { throw ExternalProfileError.invalidRules }
                if !names.contains(name) { names.append(name) }
            }
        }
        // Two CIDRs are either disjoint or nested. A nested one adds nothing.
        self.blocks = blocks.filter { inner in
            !blocks.contains { $0 != inner && $0.contains(inner.networkAddress) && $0.prefixLength < inner.prefixLength }
        }.sorted()
        self.names = names
        guard !self.blocks.isEmpty || !names.isEmpty else { throw Problem.none }
        guard names.count <= Self.maximumNames, self.blocks.count + names.count <= Self.maximumRoutes else { throw Problem.tooMany }
    }

    public static func block(_ rule: ExternalSavedRule) -> IPv4CIDR? {
        rule.kind == .ipCIDR ? try? IPv4CIDR(rule.target.contains("/") ? rule.target : rule.target + "/32") : nil
    }
    public static func name(_ rule: ExternalSavedRule) -> String? {
        switch rule.kind {
        case .domain: ExternalSavedRule.normalizedDomainValue(rule.target, suffix: false)
        case .domainSuffix: ExternalSavedRule.normalizedDomainValue(rule.target, suffix: true)
        default: nil
        }
    }
}

/// What the names currently stand for. Answers of large sites rotate, and a browser
/// may have asked a moment before or after this app did, so an address that has left
/// the answer stays for a while. Dropping it at once would break open connections.
public struct ExternalSiteAnswers: Sendable {
    public static let interval: TimeInterval = 60
    public static let retention: TimeInterval = 600
    public static let perName = 8

    /// One reviewed set of targets. `direct` ones already leave through the physical
    /// interface; they need no route and are not owned by the session.
    public struct Choice: Equatable, Sendable {
        public var routes: [IPv4CIDR] = []
        public var direct: Set<IPv4CIDR> = []
        public var addresses: [String: [IPv4Address]] = [:]
        /// Addresses left on the VPN because the session is full.
        public var omitted = 0
        public init() {}
    }

    public let sites: ExternalSites
    private var seen: [String: [IPv4Address: TimeInterval]] = [:]

    public init(_ sites: ExternalSites) { self.sites = sites }

    /// A failed or useless answer carries no new information and changes nothing.
    public mutating func record(_ name: String, _ answer: [IPv4Address], at now: TimeInterval) throws {
        let usable = Set(answer.filter(ExternalPlanner.publicApplicationHost))
        guard !usable.isEmpty else {
            if answer.isEmpty { throw ExternalSites.Problem.unanswered(name) }
            throw answer.contains(where: ExternalPlanner.isUnroutableForDirect)
                ? ExternalSites.Problem.virtualAddress(name) : .privateAddress(name)
        }
        var known = seen[name, default: [:]].filter { now - $0.value < Self.retention }
        for address in usable { known[address] = now }
        // Newest first; the order inside one answer does not matter, only that it is stable.
        seen[name] = Dictionary(uniqueKeysWithValues: Self.ranked(known).prefix(Self.perName).map { ($0, known[$0]!) })
    }

    private static func ranked(_ known: [IPv4Address: TimeInterval]) -> [IPv4Address] {
        known.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    /// Fill the session: every written address first, then the newest address of each
    /// name, then the next one of each, so that no name takes another's only place.
    /// A written address that cannot be used is an error. Of a name's answers only the
    /// unusable ones are left out, and it is an error only when none remains.
    public func choose(review: ([IPv4CIDR]) throws -> [Result<ExternalRouteProposal, ExternalError>]) throws -> Choice {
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
            let ranked = Self.ranked(seen[name] ?? [:])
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
        choice.routes = (choice.routes + taken).sorted()
        return choice
    }
}

public extension IPv4CIDR {
    /// A single address without its /32, as a person writes it.
    var shortText: String { prefixLength == 32 ? networkAddress.description : description }
}
