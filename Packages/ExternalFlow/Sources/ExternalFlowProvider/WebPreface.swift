// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation

/// Extract one comparison key from the first request only. No TLS termination,
/// URL matching, or inspection of later requests on a reused connection.
struct WebPreface {
    enum Result: Equatable { case more, unknown, name(String) }
    static let limit = 16 * 1024
    let port: UInt16
    private var bytes = [UInt8]()
    private var offset = 0
    private var hello = [UInt8]()

    init(port: UInt16) { self.port = port }

    mutating func append(_ chunk: Data) -> Result {
        bytes.append(contentsOf: chunk.prefix(Self.limit - bytes.count))
        let result: Result
        switch port {
        case 80: result = http()
        case 443: result = tls()
        default: return .unknown
        }
        return result == .more && bytes.count == Self.limit ? .unknown : result
    }

    private static func name(_ raw: String) -> Result {
        guard raw.utf8.allSatisfy({ $0 < 128 }), !raw.hasSuffix(".."),
              let name = ExternalSavedRule.normalizedDomainValue(raw, suffix: false),
              OrderedRules.names(name) != nil else { return .unknown }
        return .name(name)
    }

    /// Buffer entire reads, including any bytes after the header. The relay
    /// must see them exactly once, unchanged, even when no name was found.
    static func capture(port: UInt16, read: () async throws -> Data?) async throws -> (name: String?, bytes: Data) {
        var decoder = Self(port: port), replay = Data()
        while let next = try await read(), !next.isEmpty {
            guard next.count <= 65_536 else { throw ExternalFlowRelayEngineError.connectionFailed }
            replay.append(next)
            switch decoder.append(next) {
            case .more: continue
            case .unknown: return (nil, replay)
            case .name(let name): return (name, replay)
            }
        }
        throw ExternalFlowRelayEngineError.connectionCancelled
    }

    private mutating func http() -> Result {
        while offset + 4 <= bytes.count {
            if bytes[offset...].starts(with: [13, 10, 13, 10]) {
                let header = bytes[..<offset]
                guard header.allSatisfy({ (32...126).contains($0) || [9, 13, 10].contains($0) }) else { return .unknown }
                let lines = String(decoding: header, as: UTF8.self).components(separatedBy: "\r\n")
                guard let line = lines.first, !line.contains(where: \.isNewline) else { return .unknown }
                let parts = line.split(separator: " ", omittingEmptySubsequences: false)
                guard parts.count == 3, ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(parts[0]),
                      parts[1].hasPrefix("/"), !parts[1].contains("\t"),
                      ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]) else { return .unknown }
                var host: String?
                for field in lines.dropFirst() {
                    guard !field.contains(where: \.isNewline), let colon = field.firstIndex(of: ":"),
                          colon != field.startIndex,
                          field[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return .unknown }
                    if field[..<colon].lowercased() == "host" {
                        guard host == nil else { return .unknown }
                        var value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        if value.hasSuffix(":80") { value.removeLast(3) }
                        host = value
                    }
                }
                return host.map(Self.name) ?? .unknown
            }
            offset += 1
        }
        return .more
    }

    /// A ClientHello may span several records, each split across many reads.
    private mutating func tls() -> Result {
        while offset + 5 <= bytes.count {
            guard bytes[offset] == 22, bytes[offset + 1] == 3, (1...3).contains(bytes[offset + 2]) else { return .unknown }
            let length = Int(bytes[offset + 3]) * 256 + Int(bytes[offset + 4])
            let end = offset + 5 + length
            guard length > 0, end <= Self.limit else { return .unknown }
            guard end <= bytes.count else { return .more }
            hello.append(contentsOf: bytes[(offset + 5)..<end])
            offset = end
            guard hello.first == 1 else { return .unknown }
            if hello.count >= 4 {
                let size = 4 + Int(hello[1]) * 65536 + Int(hello[2]) * 256 + Int(hello[3])
                guard size <= Self.limit else { return .unknown }
                if hello.count >= size { return Self.clientHello(hello[4..<size]) }
            }
        }
        return .more
    }

    private struct Fields {
        var bytes: ArraySlice<UInt8>
        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard bytes.count >= count else { return nil }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count)
        }
        mutating func number(_ count: Int = 2) -> Int? {
            take(count)?.reduce(0) { $0 * 256 + Int($1) }
        }
        mutating func vector(_ count: Int = 2) -> ArraySlice<UInt8>? {
            guard let size = number(count) else { return nil }
            return take(size)
        }
    }

    private static func clientHello(_ bytes: ArraySlice<UInt8>) -> Result {
        var body = Fields(bytes: bytes)
        guard body.number() == 0x0303, body.take(32) != nil, let session = body.vector(1), session.count <= 32,
              let ciphers = body.vector(), !ciphers.isEmpty, ciphers.count.isMultiple(of: 2),
              let compression = body.vector(1), compression.elementsEqual([0]),
              let fields = body.vector(), body.bytes.isEmpty else { return .unknown }
        var extensions = Fields(bytes: fields), seen = Set<Int>()
        var host: String?
        while !extensions.bytes.isEmpty {
            guard let kind = extensions.number(), seen.insert(kind).inserted,
                  let value = extensions.vector() else { return .unknown }
            // An outer name may represent a different origin. Treat ECH (including
            // indistinguishable GREASE) as unknown, without modifying the handshake.
            if kind == 0xfe0d { return .unknown }
            guard kind == 0 else { continue }
            var list = Fields(bytes: value)
            guard list.number() == list.bytes.count, list.number(1) == 0,
                  let raw = list.vector(), list.bytes.isEmpty else { return .unknown }
            host = String(decoding: raw, as: UTF8.self)
        }
        return host.map(name) ?? .unknown
    }
}
#endif
