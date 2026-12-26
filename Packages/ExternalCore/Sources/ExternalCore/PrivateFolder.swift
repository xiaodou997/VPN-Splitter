// SPDX-License-Identifier: MIT
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A folder that only this user can read. Programs that write to it share a lock file, which is
/// never removed; links, foreign owners and other permissions are refused, never repaired.
struct PrivateFolder: Sendable {
    static let maximumBytes = 262_144
    let directory: URL
    init(_ directory: URL) { self.directory = directory }

    func locked<T>(_ body: (Open) throws -> T) throws -> T { try withDirectory { try body(Open(dir: $0)) } }

    struct Open {
        fileprivate let dir: Int32

        /// Nil when there is no such file.
        func read(_ name: String) throws -> Data? {
            let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                if errno == ENOENT { return nil }
                throw ExternalProfileError.unsafeStorage
            }
            defer { close(fd) }
            var info = stat()
            guard PrivateFolder.regular(fd), fstat(fd, &info) == 0, info.st_size > 0, info.st_size <= PrivateFolder.maximumBytes else {
                throw ExternalProfileError.unsafeStorage
            }
            var bytes = [UInt8](repeating: 0, count: Int(info.st_size) + 1)
            var used = 0
            while used < bytes.count {
                let n = bytes.withUnsafeMutableBytes { buffer in
                    #if canImport(Darwin)
                    return Darwin.read(fd, buffer.baseAddress!.advanced(by: used), buffer.count - used)
                    #else
                    return Glibc.read(fd, buffer.baseAddress!.advanced(by: used), buffer.count - used)
                    #endif
                }
                if n == 0 { break }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ExternalProfileError.readFailed }
                used += n
            }
            guard used == info.st_size, PrivateFolder.regular(fd), PrivateFolder.namedMatches(dir: dir, name: name, fd: fd) else {
                throw ExternalProfileError.readFailed
            }
            return Data(bytes.prefix(used))
        }

        /// Whole or not at all. `check` runs right before the new content takes the name.
        func replace(_ name: String, with data: Data, check: () throws -> Void) throws {
            let pending = ".pending-" + UUID().uuidString
            let fd = openat(dir, pending, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ExternalProfileError.writeFailed }
            var renamed = false
            defer {
                if !renamed && PrivateFolder.namedMatches(dir: dir, name: pending, fd: fd) { _ = unlinkat(dir, pending, 0) }
                close(fd)
            }
            try PrivateFolder.write(data, fd: fd)
            guard fsync(fd) == 0 else { throw ExternalProfileError.writeFailed }
            try check()
            guard renameat(dir, pending, dir, name) == 0 else { throw ExternalProfileError.writeFailed }
            renamed = true
            guard fsync(dir) == 0 else { throw ExternalProfileError.saveUncertain }
        }
        /// One that was never there is no error.
        func remove(_ name: String) throws {
            guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else { throw ExternalProfileError.writeFailed }
        }
    }

    private func withDirectory<T>(_ body: (Int32) throws -> T) throws -> T {
        guard directory.isFileURL, directory.path.hasPrefix("/"), getuid() == geteuid() else {
            throw ExternalProfileError.unsafeStorage
        }
        // The standard Application Support parent is OS/user managed. Validate our
        // own leaf with no-follow; never chmod or remove a pre-existing foreign path.
        let parent = directory.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path) else { throw ExternalProfileError.unsafeStorage }
        let made = directory.path.withCString { mkdir($0, 0o700) }
        guard made == 0 || errno == EEXIST else { throw ExternalProfileError.writeFailed }
        let dir = directory.path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard dir >= 0 else { throw ExternalProfileError.unsafeStorage }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_mode & 0o777 == 0o700 else { throw ExternalProfileError.unsafeStorage }
        let lock = openat(dir, "profiles.lock", O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw ExternalProfileError.unsafeStorage }
        defer { close(lock) } // Never unlink the lock inode.
        guard Self.regular(lock), Self.namedMatches(dir: dir, name: "profiles.lock", fd: lock) else {
            throw ExternalProfileError.unsafeStorage
        }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK || errno == EAGAIN { throw ExternalProfileError.busy }
            throw ExternalProfileError.unsafeStorage
        }
        return try body(dir)
    }
    fileprivate static func regular(_ fd: Int32) -> Bool {
        var value = stat()
        return fstat(fd, &value) == 0 && value.st_uid == getuid() && value.st_nlink == 1 &&
            value.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && value.st_mode & 0o777 == 0o600
    }
    fileprivate static func namedMatches(dir: Int32, name: String, fd: Int32) -> Bool {
        var opened = stat(), named = stat()
        return fstat(fd, &opened) == 0 && fstatat(dir, name, &named, AT_SYMLINK_NOFOLLOW) == 0 &&
            opened.st_dev == named.st_dev && opened.st_ino == named.st_ino && named.st_nlink == 1 &&
            named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }
    fileprivate static func write(_ data: Data, fd: Int32) throws {
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { buffer in
                #if canImport(Darwin)
                return Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                #else
                return Glibc.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                #endif
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ExternalProfileError.writeFailed }
            offset += n
        }
    }
}
