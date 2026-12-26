// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
import ProviderConfiguration

/// Where the system sends its questions for the names below wildcards while a split runs.
protocol NameListening: AnyObject, Sendable {
    var port: UInt16 { get }
    /// Without it these names could not be found any more, so the split has to end.
    var works: Bool { get }
    func close()
}

/// What the split needs from the network for that, replaced as a whole in tests.
struct NameServices: Sendable {
    typealias Reply = @Sendable (NameQuery) async -> Data
    /// `own` is the port of this app, which the original servers must not be taken from.
    var ask: @Sendable (_ name: String, _ own: NameServer) async -> NameAnswer
    var forward: @Sendable (_ query: NameQuery, _ own: NameServer) async -> Data?
    var listen: @Sendable (@escaping Reply) throws -> any NameListening

    static var system: Self {
        let memory = NameServerMemory()
        @Sendable func lookup(_ name: String, _ own: NameServer) -> NameLookup { .init(SystemResolvers.servers(for: name, except: own), memory: memory) }
        return .init(ask: { await lookup($0, $1).answer($0) }, forward: { await lookup($0.name, $1).forward($0) }, listen: { try NameListener($0) })
    }
}

/// One socket on 127.0.0.1, on a port that the system chooses. Everything happens on its queue.
final class NameListener: NameListening, @unchecked Sendable {
    let port: UInt16
    private static let maximumOpen = 128
    private let socket: Int32
    private let queue = DispatchQueue(label: "vpnsplitter.name-listener")
    private let source: any DispatchSourceRead
    private let lock = NSLock()
    private let reply: NameServices.Reply
    private var closed = false
    private var open = 0

    init(_ reply: @escaping NameServices.Reply) throws {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard socket >= 0 else { throw ApplicationSplitFailure.names }
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                fcntl(socket, F_SETFL, O_NONBLOCK) == 0 && fcntl(socket, F_SETFD, FD_CLOEXEC) == 0 &&
                    bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        port = UInt16(bigEndian: address.sin_port)
        guard ready, port >= 1024 else { Darwin.close(socket); throw ApplicationSplitFailure.names }
        self.socket = socket; self.reply = reply
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { Darwin.close(socket) }
        source.activate()
    }
    deinit { close() }
    var works: Bool { lock.withLock { !closed } }
    func close() {
        guard lock.withLock({ if closed { return false }; closed = true; return true }) else { return }
        source.cancel()
    }

    private func read() {
        var bytes = [UInt8](repeating: 0, count: 2048)
        for _ in 0..<64 where works {
            var sender = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socket, &bytes, bytes.count, 0, $0, &length) }
            }
            if count < 0 {
                if ![EAGAIN, EINTR, ECONNREFUSED].contains(errno) { close() }
                return
            }
            // More than this at once is no ordinary use. The system asks again by itself.
            guard open < Self.maximumOpen, let query = NameQuery(Data(bytes.prefix(count))) else { continue }
            open += 1
            let to = sender
            Task { [reply, weak self] in
                let answer = await reply(query)
                self?.send(answer, to)
            }
        }
    }
    private func send(_ answer: Data, _ sender: sockaddr_in) {
        queue.async { [self] in
            open -= 1
            guard works else { return }
            var to = sender
            _ = answer.withUnsafeBytes { bytes in
                withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(socket, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }
}
#endif
