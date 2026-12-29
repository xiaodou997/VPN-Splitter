// SPDX-License-Identifier: MIT
import Foundation

public enum RouteServiceError: String, Error, Codable, Sendable {
    case permission, notInstalled, registration, unavailable, identity, timedOut, rejected, busy, changed, capacity, cleanup
    /// The website and address list was not accepted. The session goes on unchanged.
    case sites
    /// The running service does not know this app's requests.
    case outdated
}

/// One website address or network, /24 to /32.
public struct RouteBlock: Codable, Hashable, Sendable {
    public let address: UInt32
    public let prefix: UInt8
    public init(address: UInt32, prefix: UInt8) { self.address = address; self.prefix = prefix }
    var valid: Bool { (24...32).contains(prefix) && address & ~(UInt32.max << (32 - UInt32(prefix))) == 0 }
}

/// One session per connection (ADR-EX-RULE-03). `open` prepares it without writing a
/// route. `update` changes what it holds: single hosts of selected applications, and
/// the complete list of websites and addresses. `leave` gives all hosts back while
/// the sites stay; `stop` ends everything. `names` sends the system's questions for these
/// domains to a port of the app on this Mac, for as long as the session lasts
/// (ADR-RULE-WILD-01); an empty list ends that.
public struct RouteRequest: Codable, Sendable {
    // `open` is new on purpose: a service that is still an older version refuses it
    // instead of accepting a session whose site list it would ignore.
    // The same goes for `names`.
    public enum Action: String, Codable, Sendable { case hello, open, update, names, leave, stop, audit, quiesce }
    public static let maximumBytes = 16_384
    public static let maximumSites = 192
    public static let maximumNames = 16
    public let id: UUID
    public let session: UUID
    public let sequence: UInt64
    public let index: UInt32
    public let action: Action
    public let add: [UInt32]
    public let release: [UInt32]
    /// The complete list. Nil keeps the current one.
    public let sites: [RouteBlock]?
    /// Domains, each with everything below it, and the port on 127.0.0.1 that answers for them.
    public let names: [String]?
    public let port: UInt16?
    public init(_ action: Action, session: UUID, sequence: UInt64, index: UInt32,
                add: [UInt32] = [], release: [UInt32] = [], sites: [RouteBlock]? = nil, names: [String]? = nil, port: UInt16? = nil) {
        self.sites = sites
        self.names = names
        self.port = port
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
              action == .update || (add.isEmpty && release.isEmpty && sites == nil),
              sites.map({ $0.count <= Self.maximumSites && Set($0).count == $0.count && $0.allSatisfy(\.valid) }) ?? true,
              (action == .names) == (names != nil), (names?.isEmpty == false) == (port != nil), port ?? 1024 >= 1024,
              names.map({ $0.count <= Self.maximumNames && Set($0).count == $0.count && $0.allSatisfy(Self.isDomain) }) ?? true,
              index > 0 || [.hello, .audit, .quiesce].contains(action) else { throw RouteServiceError.rejected }
    }
    /// Never a whole top-level domain, and never the empty one, which would mean every name.
    static func isDomain(_ text: String) -> Bool {
        let labels = text.utf8.split(separator: 46, omittingEmptySubsequences: false)
        return text.utf8.count <= 253 && labels.count > 1 && labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != 45 && label.last != 45 &&
                label.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }
}

public struct RouteResponse: Codable, Sendable {
    public let id: UUID
    public let error: RouteServiceError?
    /// Added hosts that cannot leave directly, such as a DNS server the system uses.
    /// They have no row; the session goes on with the others (ADR-EX-FLOW-16).
    public let refused: [UInt32]?
    public init(_ id: UUID, error: RouteServiceError? = nil, refused: [UInt32] = []) {
        self.id = id
        self.error = error
        self.refused = refused.isEmpty ? nil : refused
    }
    /// Only hosts that this request wanted to add can be refused.
    public func refusals(of request: RouteRequest) throws -> [UInt32] {
        let list = refused ?? []
        guard Set(list).count == list.count, Set(list).isSubset(of: request.add) else { throw RouteServiceError.rejected }
        return list
    }
}

#if os(macOS)
import Darwin
import Security
import ServiceManagement

@objc public protocol ExternalHelperXPC {
    func request(_ data: Data, reply: @escaping @Sendable (Data) -> Void)
}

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
        _ = try compiled(rule)
        return rule
    }

    /// Checked here first: the setters of Foundation raise Objective-C exceptions.
    private static func compiled(_ text: String) throws -> SecRequirement {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &result) == errSecSuccess, let result else {
            throw RouteServiceError.identity
        }
        return result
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
              SecCodeCheckValidity(code, [], try compiled(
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
        _ = try await replaceIfUpdated { try await unregisterEvenIfSilent() }
    }
    /// The running service could not clean up. An older one may only be able to look, so
    /// the one in this app takes its place (ADR-EX-INT-20). It holds no session: it takes one
    /// connection at a time and has just answered ours. False when it is the same one.
    public static func replaceAfterRefusal() async throws -> Bool {
        try await replaceIfUpdated { try await service.unregister() }
    }
    private static func replaceIfUpdated(_ unregister: @escaping @MainActor () async throws -> Void) async throws -> Bool {
        guard status == .enabled, try registeredCode != bundledCode() else { return false }
        // Not cancelled with the caller: never stop between the two steps.
        try await Task { @MainActor in
            try await unregister()
            // macOS can refuse a registration for a moment after the removal.
            for delay in [0, 500, 1000, 2000] {
                try await Task.sleep(for: .milliseconds(delay))
                do { return try register() }
                catch RouteServiceError.registration where delay < 2000 { continue }
            }
        }.value
        return true
    }

    private static func unregisterEvenIfSilent() async throws {
        do { try await unregister() }
        catch let error as RouteServiceError where [.identity, .unavailable, .timedOut].contains(error) {
            // The replaced service may be unable to answer. It restores its
            // own routes when macOS ends it.
            try await service.unregister()
        }
    }

    /// For an uninstall. The caller has checked that no recovery record exists.
    public static func removeIfRegistered() async throws {
        if isRegistered(status) { // macOS reports removing nothing as an error.
            do { try await unregisterEvenIfSilent() }
            catch let error as RouteServiceError { throw error } catch { throw RouteServiceError.registration }
            guard !isRegistered(status) else { throw RouteServiceError.registration }
        }
        registeredCode = nil
    }
    static func isRegistered(_ status: SMAppService.Status) -> Bool { status == .enabled || status == .requiresApproval }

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

    /// Returns the added hosts that the service refused.
    @discardableResult
    public func send(_ action: RouteRequest.Action, add: [UInt32] = [], release: [UInt32] = [],
                     sites: [RouteBlock]? = nil, names: [String]? = nil, port: UInt16? = nil) async throws -> [UInt32] {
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
        return try await exchange(.init(action, session: session, sequence: sequence, index: index,
                                        add: add, release: release, sites: sites, names: names, port: port))
    }

    @discardableResult
    private func exchange(_ request: RouteRequest) async throws -> [UInt32] {
        try request.validate()
        guard let connection, waiting == nil else { throw RouteServiceError.unavailable }
        let message = try JSONEncoder().encode(request)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            waiting = (request.id, continuation)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds([.stop, .audit].contains(request.action) ? 45 : 8)) } catch { return }
                self?.finish(request.id, result: .failure(RouteServiceError.timedOut))
            }
            // XPC invokes this on its own queue. Without @Sendable the closure
            // inherits MainActor and traps before it can report a rejected reply.
            let remote = connection.remoteObjectProxyWithErrorHandler { @Sendable [weak self] error in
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
              reply.id == request.id else {
            close()
            // A service that cannot read the request answers with nothing.
            throw data.isEmpty && [.open, .names].contains(request.action) ? RouteServiceError.outdated : .rejected
        }
        if let error = reply.error {
            guard error == .sites else { close(); throw error }
            sequence += 1
            throw error
        }
        do {
            let refused = try reply.refusals(of: request)
            sequence += 1
            return refused
        } catch { close(); throw error }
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
