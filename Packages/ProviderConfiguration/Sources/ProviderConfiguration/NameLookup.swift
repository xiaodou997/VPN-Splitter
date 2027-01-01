// SPDX-License-Identifier: MIT
#if canImport(Network)
import Foundation
import Network
import PolicyCore

/// A server of the system or of the VPN, as an address.
public struct NameServer: Hashable, Sendable {
    public let host: String
    public let port: UInt16
    public init(_ host: String, port: UInt16 = 53) { self.host = host; self.port = port }
}

/// Questions of this program that are on their way. Inside the tunnel they pass the same place
/// as everybody else's, and must not be answered by whoever asked them.
public final class OwnQuestions: @unchecked Sendable {
    private struct Key: Hashable { let id: UInt16, name: String }
    private let lock = NSLock()
    private var open: [Key: Int] = [:]
    public init() {}
    func begin(_ id: UInt16, _ name: String) { lock.withLock { open[.init(id: id, name: name), default: 0] += 1 } }
    func end(_ id: UInt16, _ name: String) {
        lock.withLock {
            let key = Key(id: id, name: name), left = (open[key] ?? 1) - 1
            open[key] = left > 0 ? left : nil
        }
    }
    public func contains(_ query: NameQuery) -> Bool { lock.withLock { open[.init(id: query.id, name: query.name)] != nil } }
}

/// Which server answered last. For a minute it is asked first, so that a dead one before it does
/// not slow down every name.
public final class NameServerMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var good: (server: NameServer, at: ContinuousClock.Instant)?
    public init() {}
    func order(_ servers: [NameServer]) -> [NameServer] {
        lock.withLock {
            guard let good, servers.contains(good.server), .now - good.at < .seconds(60) else { return servers }
            return [good.server] + servers.filter { $0 != good.server }
        }
    }
    func note(_ server: NameServer) {
        lock.withLock { if good?.server != server || .now - good!.at >= .seconds(60) { good = (server, .now) } }
    }
}

/// Asks DNS servers directly, with one datagram for each question. The next server is asked as
/// well when one takes longer than usual, and the first answer counts. Names and addresses are
/// neither logged nor kept here.
public struct NameLookup: Sendable {
    static let patience = 0.7, limit = 1.5
    private let servers: [NameServer]
    private let interface: NWInterface?
    private let own: OwnQuestions?
    private let memory: NameServerMemory?

    /// `interface`: the only way the questions may take. Nil: where the system sends them.
    public init(_ servers: [NameServer], interface: NWInterface? = nil, own: OwnQuestions? = nil, memory: NameServerMemory? = nil) {
        self.servers = Array((memory?.order(servers) ?? servers).prefix(3)); self.interface = interface; self.own = own; self.memory = memory
    }

    /// Both families of one name.
    public func answer(_ name: String) async -> NameAnswer {
        async let first = addresses(name, .ipv4), second = addresses(name, .ipv6)
        let (ipv4, ipv6) = await (first, second)
        return .init(ipv4: ipv4?.ipv4, ipv6: ipv6?.ipv6)
    }
    /// Nil when no server had an answer.
    public func addresses(_ name: String, _ family: ManagedDNSMessage.Family) async -> ManagedSiteAddresses? {
        await first { server in
            let id = UInt16.random(in: .min ... .max)
            own?.begin(id, name)
            defer { own?.end(id, name) }
            return await Question(server, interface).ask(ManagedDNSMessage.question(name, family, id: id)) { data in
                switch ManagedDNSMessage.reply(data, to: name, family, id: id) {
                case .unrelated: nil
                case .refused: .some(nil)
                case .addresses(let found): .some(found)
                }
            }
        }
    }
    /// A question of another kind, unchanged, and what the server says to it.
    public func forward(_ query: NameQuery) async -> Data? {
        await first { server in
            await Question(server, interface).ask(query.message) { query.matches($0) ? .some($0) : nil }
        }
    }

    /// One short, interface-bound attempt for an explicitly selected website.
    public static func forwardOnce(_ query: NameQuery, to server: NameServer, interface: NWInterface) async -> Data? {
        guard !Task.isCancelled else { return nil }
        return await Question(server, interface).ask(query.message, timeout: 0.7) { query.matches($0) ? .some($0) : nil }
    }

    /// Two rounds. One that refuses is not waited for.
    private func first<Value: Sendable>(_ ask: @escaping @Sendable (NameServer) async -> Value?) async -> Value? {
        let attempts = servers + servers
        guard !attempts.isEmpty else { return nil }
        return await withTaskGroup(of: (asked: Bool, value: Value?).self) { group in
            var next = attempts.startIndex, open = 0
            func begin() {
                let server = attempts[next]
                next += 1; open += 1
                group.addTask {
                    let value = await ask(server)
                    if value != nil { memory?.note(server) }
                    return (true, value)
                }
                group.addTask { try? await Task.sleep(for: .seconds(Self.patience)); return (false, nil) }
            }
            begin()
            for await result in group {
                if let value = result.value { group.cancelAll(); return value }
                if result.asked { open -= 1 }
                // Either it took long, or nobody is being asked any more.
                if next < attempts.endIndex, !result.asked && open > 0 || open == 0 { begin() }
                else if open == 0 { break }
            }
            group.cancelAll()
            return nil
        }
    }

    /// One datagram and its reply. Everything happens on the queue.
    private final class Question<Value: Sendable>: @unchecked Sendable {
        /// Nil: not a reply to this question. `.some(nil)`: this server has no opinion.
        typealias Reader = @Sendable (Data) -> Value??
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "vpnsplitter.name-lookup")
        private var done: CheckedContinuation<Value?, Never>?
        private var over = false

        init(_ server: NameServer, _ interface: NWInterface?) {
            let parameters = NWParameters.udp
            parameters.requiredInterface = interface
            connection = NWConnection(host: NWEndpoint.Host(server.host), port: NWEndpoint.Port(rawValue: server.port) ?? 53, using: parameters)
        }
        /// Nil when nothing useful came back in time.
        func ask(_ message: Data, timeout: Double = NameLookup.limit, _ read: @escaping Reader) async -> Value? {
            await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    queue.async { [self] in
                        guard !over else { done.resume(returning: nil); return }
                        self.done = done
                        connection.stateUpdateHandler = { [weak self] in if case .failed = $0 { self?.finish(nil) } }
                        connection.start(queue: queue)
                        connection.send(content: message, completion: .contentProcessed { [weak self] error in
                            if error != nil { self?.finish(nil) }
                        })
                        receive(read)
                        queue.asyncAfter(deadline: .now() + timeout) { self.finish(nil) }
                    }
                }
            } onCancel: { queue.async { self.finish(nil) } }
        }
        private func receive(_ read: @escaping Reader) {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, self.done != nil else { return }
                guard error == nil, let data else { self.finish(nil); return }
                if let value = read(data) { self.finish(value) } else { self.receive(read) }
            }
        }
        private func finish(_ value: Value?) {
            over = true
            guard let done else { return }
            self.done = nil
            connection.cancel()
            done.resume(returning: value)
        }
    }
}
#endif
