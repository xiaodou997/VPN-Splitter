// SPDX-License-Identifier: MIT
import Foundation

public enum RouteServiceError: String, Error, Codable, Sendable {
    case permission, notInstalled, registration, unavailable, identity, timedOut, rejected, busy, changed, capacity, cleanup
}

public struct RouteRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case hello, begin, update, stop, audit, quiesce }
    public let id: UUID
    public let session: UUID
    public let sequence: UInt64
    public let index: UInt32
    public let action: Action
    public let add: [UInt32]
    public let release: [UInt32]
    public init(_ action: Action, session: UUID, sequence: UInt64, index: UInt32,
                add: [UInt32] = [], release: [UInt32] = []) {
        self.id = UUID()
        self.action = action
        self.session = session
        self.sequence = sequence
        self.index = index
        self.add = add
        self.release = release
    }
    public func validate() throws {
        guard sequence < .max, add.count <= 8, release.count <= 8,
              Set(add).count == add.count, Set(release).count == release.count, Set(add).isDisjoint(with: release),
              action == .update || (add.isEmpty && release.isEmpty),
              index > 0 || [.hello, .audit, .quiesce].contains(action) else { throw RouteServiceError.rejected }
    }
}

public struct RouteResponse: Codable, Sendable {
    public let id: UUID
    public let error: RouteServiceError?
    public init(_ id: UUID, error: RouteServiceError? = nil) { self.id = id; self.error = error }
}

#if os(macOS)
import Darwin
import Security
import ServiceManagement

public enum RouteServiceIdentity {
    public static let label = "io.github.xiaodou997.VPNSplitter.RouteService"
    public static let plist = label + ".plist"

    public static func requirement(_ team: String, service: Bool) throws -> String {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw RouteServiceError.identity
        }
        let id = service ? label : "io.github.xiaodou997.VPNSplitter.FlowProbe"
        var rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        if !service { rule += " and info[VPNApplicationSplit] = \"Product1\"" }
        for key in ["get-task-allow", "cs.disable-library-validation", "cs.allow-dyld-environment-variables",
                    "cs.allow-unsigned-executable-memory"] {
            rule += " and ! (entitlement[\"com.apple.security.\(key)\"] exists)"
        }
        _ = try ExternalControlIdentity.compiledRequirement(rule)
        return rule
    }

    public static func team(service: Bool) throws -> String {
        var code: SecCode?
        var binary: SecStaticCode?
        var info: CFDictionary?
        guard getuid() == geteuid(), (getuid() == 0) == service,
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
              SecCodeCopySigningInformation(binary, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], let team = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              let status = fields[kSecCodeInfoFlags as String] as? NSNumber, status.uint32Value & 0x10000 != 0,
              SecCodeCheckValidity(code, [], try ExternalControlIdentity.compiledRequirement(
                  requirement(team, service: service))) == errSecSuccess else { throw RouteServiceError.identity }
        return team
    }
}

@MainActor public final class RouteServiceClient {
    private static var service: SMAppService { .daemon(plistName: RouteServiceIdentity.plist) }
    public static var status: SMAppService.Status { service.status }

    public static var hasServiceFiles: Bool {
        let base = Bundle.main.bundleURL.appendingPathComponent("Contents/Library")
        let config = base.appendingPathComponent("LaunchDaemons").appendingPathComponent(RouteServiceIdentity.plist)
        let executable = base.appendingPathComponent("LaunchServices/VPNRouteService")
        return FileManager.default.isReadableFile(atPath: config.path) &&
            FileManager.default.isExecutableFile(atPath: executable.path)
    }

    // On a fresh installation BTM can return notFound for the absent
    // registration record even after it has parsed both bundle resources.
    public static func needsRegistration(_ status: SMAppService.Status, files: Bool) throws -> Bool {
        guard files else { throw RouteServiceError.notInstalled }
        switch status {
        case .notFound, .notRegistered: return true
        case .enabled: return false
        case .requiresApproval: throw RouteServiceError.permission
        @unknown default: throw RouteServiceError.registration
        }
    }

    public static func register() throws {
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications" else {
            throw RouteServiceError.notInstalled
        }
        _ = try RouteServiceIdentity.team(service: false)
        let daemon = service
        if try needsRegistration(daemon.status, files: hasServiceFiles) {
            do { try daemon.register() }
            catch {
                switch daemon.status {
                case .enabled: break
                case .requiresApproval: throw RouteServiceError.permission
                default: throw RouteServiceError.registration
                }
            }
            registeredCode = try bundledCode()
        }
        guard daemon.status == .enabled else { throw RouteServiceError.permission }
    }

    /// Identifies the executable that was last registered. It is not a secret.
    private static let codeKey = "routeServiceRegisteredCode"
    private static var registeredCode: String? {
        get { UserDefaults.standard.string(forKey: codeKey) }
        set { UserDefaults.standard.set(newValue, forKey: codeKey) }
    }

    private static func bundledCode() throws -> String {
        let file = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/VPNRouteService")
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else {
            throw RouteServiceError.identity
        }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    /// Replacing the app leaves the old service process running, and macOS asks
    /// for a new registration when the executable has changed (ADR-EX-INT-18).
    /// The caller has checked that no session or recovery record exists.
    public static func registerAgainIfUpdated() async throws {
        guard status == .enabled, try registeredCode != bundledCode() else { return }
        // Not cancelled with the caller: never stop between the two steps.
        try await Task { @MainActor in
            do { try await unregister() }
            catch let error as RouteServiceError where [.identity, .unavailable, .timedOut].contains(error) {
                // The replaced service may be unable to answer. It restores its
                // own routes when macOS ends it.
                try await service.unregister()
            }
            // macOS can refuse a registration for a moment after the removal.
            for delay in [0, 500, 1000, 2000] {
                try await Task.sleep(for: .milliseconds(delay))
                do { return try register() }
                catch RouteServiceError.registration where delay < 2000 { continue }
            }
        }.value
    }

    public static func checkConnection() async throws {
        let client = RouteServiceClient(session: UUID(), index: 0)
        defer { client.close() }
        try await client.send(.quiesce)
    }

    public static func unregister() async throws {
        if status == .enabled {
            let client = RouteServiceClient(session: UUID(), index: 0)
            defer { client.close() }
            try await client.send(.quiesce)
        }
        try await service.unregister()
        registeredCode = nil
    }

    private let session: UUID
    private let index: UInt32
    private var sequence: UInt64 = 0
    private var connection: NSXPCConnection?
    private var waiting: (UUID, CheckedContinuation<Data, Error>)?
    private var timeout: Task<Void, Never>?
    private var closed = false

    public init(session: UUID, index: UInt32) { self.session = session; self.index = index }

    public func send(_ action: RouteRequest.Action, add: [UInt32] = [], release: [UInt32] = []) async throws {
        guard !closed else { throw RouteServiceError.unavailable }
        if connection == nil {
            guard Self.status == .enabled else { throw RouteServiceError.permission }
            let team = try RouteServiceIdentity.team(service: false)
            let channel = NSXPCConnection(machServiceName: RouteServiceIdentity.label, options: .privileged)
            channel.setCodeSigningRequirement(try RouteServiceIdentity.requirement(team, service: true))
            channel.remoteObjectInterface = NSXPCInterface(with: ExternalHelperXPC.self)
            let failed: @Sendable () -> Void = { [weak self] in Task { @MainActor in self?.close() } }
            channel.interruptionHandler = failed
            channel.invalidationHandler = failed
            connection = channel
            channel.resume()
            try await exchange(.init(.hello, session: session, sequence: 0, index: index))
            guard channel.effectiveUserIdentifier == 0 else { close(); throw RouteServiceError.identity }
        }
        try await exchange(.init(action, session: session, sequence: sequence, index: index, add: add, release: release))
    }

    private func exchange(_ request: RouteRequest) async throws {
        try request.validate()
        guard let connection, waiting == nil else { throw RouteServiceError.unavailable }
        let message = try JSONEncoder().encode(request)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            waiting = (request.id, continuation)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(request.action == .stop ? 45 : 8)) } catch { return }
                self?.finish(request.id, result: .failure(RouteServiceError.timedOut))
            }
            let remote = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
                let failure: RouteServiceError = (error as NSError).code == NSXPCConnectionCodeSigningRequirementFailure
                    ? .identity : .unavailable
                Task { @MainActor in self?.finish(request.id, result: .failure(failure)) }
            }
            guard let proxy = remote as? ExternalHelperXPC else { close(); return }
            proxy.request(message) { [weak self] response in
                Task { @MainActor in self?.finish(request.id, result: .success(response)) }
            }
        }
        guard data.count <= 512, let reply = try? JSONDecoder().decode(RouteResponse.self, from: data),
              reply.id == request.id else { close(); throw RouteServiceError.rejected }
        if let error = reply.error { close(); throw error }
        sequence += 1
    }

    private func finish(_ id: UUID, result: Result<Data, Error>) {
        guard let (pending, waiter) = waiting, pending == id else { return }
        waiting = nil
        timeout?.cancel()
        timeout = nil
        waiter.resume(with: result)
        if case .failure = result { close() }
    }

    public func close() {
        closed = true
        connection?.invalidate()
        connection = nil
        if let (id, _) = waiting { finish(id, result: .failure(RouteServiceError.unavailable)) }
    }
}
#endif
