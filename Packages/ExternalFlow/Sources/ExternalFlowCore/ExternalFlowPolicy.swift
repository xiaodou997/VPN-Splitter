// SPDX-License-Identifier: MIT
import Foundation
import ExternalCore
import PolicyCore
import ExternalFlowWire

public enum ExternalFlowCompileError: Error, Equatable, Sendable {
    case invalidProfile
    case duplicateApplicationBinding
    case unresolvedApplication(UUID)
    case invalidSigningIdentifier(UUID)
}

public struct ExternalApplicationBinding: Equatable, Sendable {
    public let ruleID: UUID
    public let signingIdentifier: String
    public init(ruleID: UUID, signingIdentifier: String) {
        self.ruleID = ruleID; self.signingIdentifier = signingIdentifier
    }
}

public struct ExternalFlowDescriptor: Equatable, Sendable {
    public let sourceAppSigningIdentifier: String?
    public let remoteHostname: String?
    public let destinationIPv4: IPv4Address?
    public init(sourceAppSigningIdentifier: String?, remoteHostname: String?, destinationIPv4: IPv4Address?) {
        self.sourceAppSigningIdentifier = sourceAppSigningIdentifier
        self.remoteHostname = remoteHostname
        self.destinationIPv4 = destinationIPv4
    }
}

public enum ExternalFlowDecision: Equatable, Sendable {
    case direct(ruleID: UUID)
    case systemDefault
}

public struct ExternalFlowEvaluation: Sendable {
    public let decision: ExternalFlowDecision
    public let matchedApplication: Bool
    public let skippedDomain: Bool
}

public struct ExternalFlowPolicy: Sendable {
    private enum Matcher: Sendable {
        case ip(IPv4CIDR)
        case domain(String)
        case suffix(String)
        case keyword(String)
        case application(String)
    }
    private struct Rule: Sendable {
        let id: UUID
        let matcher: Matcher
    }
    private let rules: [Rule]
    private enum HostUse: Sendable { case none, domain, keyword }
    private let hostUse: HostUse

    public init(profile: ExternalSavedProfile, applicationBindings: [ExternalApplicationBinding] = []) throws {
        let profile = try profile.validated()
        var bindings: [UUID: String] = [:]
        for binding in applicationBindings {
            guard bindings[binding.ruleID] == nil else { throw ExternalFlowCompileError.duplicateApplicationBinding }
            let value = binding.signingIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.validSigningIdentifier(value) else {
                throw ExternalFlowCompileError.invalidSigningIdentifier(binding.ruleID)
            }
            bindings[binding.ruleID] = value
        }
        var compiled: [Rule] = []
        var usage = HostUse.none
        for rule in profile.rules where rule.enabled {
            switch rule.kind {
            case .ipCIDR:
                guard let cidr = try? IPv4CIDR(rule.target) else { throw ExternalFlowCompileError.invalidProfile }
                compiled.append(.init(id: rule.id, matcher: .ip(cidr)))
            case .domain:
                if usage == .none { usage = .domain }
                compiled.append(.init(id: rule.id, matcher: .domain(rule.target)))
            case .domainSuffix:
                if usage == .none { usage = .domain }
                compiled.append(.init(id: rule.id, matcher: .suffix(rule.target)))
            case .domainKeyword:
                usage = .keyword
                compiled.append(.init(id: rule.id, matcher: .keyword(rule.target)))
            case .application:
                let signing = rule.applicationIdentifier ?? bindings[rule.id]
                guard let signing else { throw ExternalFlowCompileError.unresolvedApplication(rule.id) }
                guard Self.validSigningIdentifier(signing) else {
                    throw ExternalFlowCompileError.invalidSigningIdentifier(rule.id)
                }
                compiled.append(.init(id: rule.id, matcher: .application(signing)))
            // The relay decides about these by the address, see RegionRelay. This policy has no data for them.
            case .geoSite, .region, .ipCIDR6: throw ExternalFlowCompileError.invalidProfile
            }
        }
        self.rules = compiled
        hostUse = usage
    }

    public func evaluate(_ flow: ExternalFlowDescriptor) -> ExternalFlowDecision {
        evaluateWithDiagnostics(flow).decision
    }

    public func evaluateWithDiagnostics(_ flow: ExternalFlowDescriptor) -> ExternalFlowEvaluation {
        var skipped = false
        let host = hostUse == .none ? nil : Self.normalizedObservedHostname(flow.remoteHostname)
        let ascii = hostUse == .keyword && host?.utf8.allSatisfy { $0 < 128 } == true
        for rule in rules {
            let matched: Bool
            switch rule.matcher {
            case .ip(let cidr):
                matched = flow.destinationIPv4.map(cidr.contains) ?? false
            case .domain(let value):
                if flow.remoteHostname == nil { skipped = true }
                matched = host == value
            case .suffix(let value):
                if flow.remoteHostname == nil { skipped = true }
                matched = host.map { $0 == value || ($0.hasSuffix(value) && $0.hasSuffix("." + value)) } == true
            case .keyword(let value):
                if flow.remoteHostname == nil { skipped = true }
                // Keywords are validated ASCII. Preserve canonical String semantics
                // on observed Unicode names, including combining characters.
                if let name = host {
                    matched = ascii ? Self.asciiContains(name, value) : name.contains(value)
                } else { matched = false }
            case .application(let signing):
                matched = flow.sourceAppSigningIdentifier == signing
            }
            if matched {
                let app: Bool
                if case .application = rule.matcher { app = true } else { app = false }
                return .init(decision: .direct(ruleID: rule.id), matchedApplication: app, skippedDomain: skipped)
            }
        }
        return .init(decision: .systemDefault, matchedApplication: false, skippedDomain: skipped)
    }

    /// Both inputs are nonempty, bounded ASCII. No C-string conversion:
    /// an embedded NUL in observed metadata must not truncate the search.
    private static func asciiContains(_ host: String, _ keyword: String) -> Bool {
        guard host.utf8.count >= keyword.utf8.count else { return false }
        return host.utf8.withContiguousStorageIfAvailable { text in
            keyword.utf8.withContiguousStorageIfAvailable { key in
                memmem(text.baseAddress, text.count, key.baseAddress, key.count) != nil
            } ?? host.contains(keyword)
        } ?? host.contains(keyword)
    }

    private static func normalizedObservedHostname(_ value: String?) -> String? {
        guard var value, let first = value.utf8.first, let last = value.utf8.last else { return nil }
        // Printable ASCII endpoints cannot be trimmed. All other inputs use
        // Foundation's full Unicode whitespace and newline semantics.
        if !(33...126).contains(first) || !(33...126).contains(last) {
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        value = value.lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, value.utf8.count <= 253 else { return nil }
        return value
    }
    private static func validSigningIdentifier(_ value: String) -> Bool {
        (1...255).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                byte == 45 || byte == 46 || byte == 95
        }
    }
}
