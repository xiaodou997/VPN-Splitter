// SPDX-License-Identifier: MIT
import Foundation
import ExternalCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Root-local write-ahead intent, NOT a serialized route ownership receipt.
/// Startup NEVER deletes routes from this file. A new invocation may only audit
/// all planned prefixes and clear the marker after independent all-scope absence.
public final class ExternalLeaseFileJournal: ExternalLeaseJournaling {
    private struct Header: Codable {
        let schema: String
        let session: UUID
        let routes: [ExternalLeaseRoute]
    }
    private let directoryFD: Int32
    private let lockFD: Int32
    private let owner: uid_t
    private let maximum: Int
    private var activeFD: Int32 = -1
    private var count = 0
    private var sessionID: UUID?
    private var auditedRoutes: [ExternalLeaseRoute]?
    /// Room for a full session of 384 rows, and for its records after the last amend.
    private static let headerLimit = 73_728
    private static let fileLimit = 147_456
    private static let schema = "external-lease-intent-v1"
    private static let events: Set<String> = ["willAdd", "addAcknowledged", "addReadback", "willRemove", "removeReadback", "alreadyAbsent"]
    // Separate metadata-only trial namespace. The GUI can stat the known
    // name, but cannot enumerate the directory or read either 0600 file.
    private static let trialPath = "/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial"
    private static let legacyPath = "/private/var/run/io.github.xiaodou997.VPNSplitter.ExternalLease"
    private var exclusion: ExternalLeaseFileJournal?

    public static func scopeTrialHost() throws -> ExternalLeaseFileJournal {
        guard getuid() == 0, geteuid() == 0 else { throw ExternalLeaseFailure.consentRequired }
        let trial = try ExternalLeaseFileJournal(directory: URL(fileURLWithPath: trialPath), owner: 0, trial: true)
        var info = stat()
        if lstat(legacyPath, &info) == 0 {
            let other = try ExternalLeaseFileJournal(directory: URL(fileURLWithPath: legacyPath), owner: 0)
            guard try other.auditCandidates().isEmpty else { throw ExternalLeaseFailure.recoveryRequired }
            trial.exclusion = other
        } else if errno != ENOENT { throw ExternalLeaseFailure.recoveryRequired }
        return trial
    }

    public static func foregroundHost() throws -> ExternalLeaseFileJournal {
        guard getuid() == 0, geteuid() == 0 else { throw ExternalLeaseFailure.consentRequired }
        // Parent is OS-owned. Never use HOME, SUDO_UID, a user-provided filename, or
        // a path inside the writable checkout for root journal/lock publication.
        let legacy = try ExternalLeaseFileJournal(directory: URL(fileURLWithPath: legacyPath), owner: 0)
        var info = stat()
        if lstat(trialPath, &info) == 0 {
            let trial = try ExternalLeaseFileJournal(directory: URL(fileURLWithPath: trialPath), owner: 0, trial: true)
            guard try trial.auditCandidates().isEmpty else { throw ExternalLeaseFailure.recoveryRequired }
            legacy.exclusion = trial
        } else if errno != ENOENT { throw ExternalLeaseFailure.recoveryRequired }
        return legacy
    }
    // Internal injection for temporary-file tests. Production paths are fixed above.
    init(directory: URL, owner: uid_t, trial: Bool = false) throws {
        maximum = trial ? ExternalLeaseTransaction.hostLimit + ExternalLeaseTransaction.siteLimit : 8
        let mode: mode_t = trial ? 0o711 : 0o700
        let made = directory.path.withCString { mkdir($0, mode) }
        guard made == 0 || errno == EEXIST else { throw ExternalLeaseFailure.journalFailed }
        let dir = directory.path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard dir >= 0 else { throw ExternalLeaseFailure.journalFailed }
        var info = stat()
        // mkdir applies the caller's umask. Only the directory made here gets its
        // mode set; one that already existed is checked as it is, never repaired.
        if made == 0 {
            guard fstat(dir, &info) == 0, info.st_uid == owner, fchmod(dir, mode) == 0 else {
                close(dir); throw ExternalLeaseFailure.journalFailed
            }
        }
        guard fstat(dir, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == owner, info.st_mode & 0o7777 == mode else {
            close(dir); throw ExternalLeaseFailure.journalFailed
        }
        let lock = openat(dir, "lease.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { close(dir); throw ExternalLeaseFailure.journalFailed }
        guard Self.regular(lock, owner: owner), flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            close(lock); close(dir); throw ExternalLeaseFailure.journalFailed
        }
        directoryFD = dir; lockFD = lock; self.owner = owner
    }
    deinit {
        if activeFD >= 0 { close(activeFD) }
        close(lockFD); close(directoryFD) // Never unlink a lock to release it.
    }
    public func begin(session: UUID, routes: [ExternalLeaseRoute]) throws {
        guard activeFD < 0, (1...maximum).contains(routes.count) else { throw ExternalLeaseFailure.journalFailed }
        let data: Data
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(Header(schema: Self.schema, session: session, routes: routes)) + Data([10])
        } catch { throw ExternalLeaseFailure.journalFailed }
        guard data.count <= Self.headerLimit else { throw ExternalLeaseFailure.journalFailed }
        let fd = openat(directoryFD, "active", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ExternalLeaseFailure.recoveryRequired }
        activeFD = fd; count = routes.count; sessionID = session
        guard Self.regular(fd, owner: owner) else { throw ExternalLeaseFailure.journalFailed }
        // A failed/partial write leaves its marker and blocks another lease. No
        // route write occurs until both file and directory synchronization succeed.
        try writeAll(data, to: fd)
        guard fsync(fd) == 0, fsync(directoryFD) == 0 else { throw ExternalLeaseFailure.journalFailed }
    }
    public func record(_ event: String, index: Int) throws {
        guard activeFD >= 0, index >= 0, index < count, Self.events.contains(event) else {
            throw ExternalLeaseFailure.journalFailed
        }
        try writeAll(Data("\(index) \(event)\n".utf8), to: activeFD)
        guard fsync(activeFD) == 0 else { throw ExternalLeaseFailure.journalFailed }
    }
    /// Sustained domain refresh: atomically replace the marker route list with the
    /// currently intended owned set, then rebind the descriptor. A crash leaves either
    /// the old or the new complete marker; the recovery audit reads only the header.
    public func amend(routes: [ExternalLeaseRoute]) throws {
        guard activeFD >= 0, let session = sessionID, (1...maximum).contains(routes.count) else {
            throw ExternalLeaseFailure.journalFailed
        }
        let data: Data
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(Header(schema: Self.schema, session: session, routes: routes)) + Data([10])
        } catch { throw ExternalLeaseFailure.journalFailed }
        guard data.count <= Self.headerLimit else { throw ExternalLeaseFailure.journalFailed }
        _ = unlinkat(directoryFD, "active.amend", 0) // Stale temp from a crashed amend is ours.
        let fd = openat(directoryFD, "active.amend", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ExternalLeaseFailure.journalFailed }
        do {
            guard Self.regular(fd, owner: owner) else { throw ExternalLeaseFailure.journalFailed }
            try writeAll(data, to: fd)
            guard fsync(fd) == 0 else { throw ExternalLeaseFailure.journalFailed }
        } catch {
            close(fd); _ = unlinkat(directoryFD, "active.amend", 0)
            throw error
        }
        guard renameat(directoryFD, "active.amend", directoryFD, "active") == 0 else {
            close(fd); throw ExternalLeaseFailure.journalFailed
        }
        close(fd)
        guard fsync(directoryFD) == 0 else { throw ExternalLeaseFailure.journalFailed }
        close(activeFD); activeFD = -1
        let reopened = openat(directoryFD, "active", O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard reopened >= 0, Self.regular(reopened, owner: owner),
              lseek(reopened, 0, SEEK_END) >= 0 else {
            if reopened >= 0 { close(reopened) }
            throw ExternalLeaseFailure.journalFailed
        }
        activeFD = reopened; count = routes.count
    }
    public func finish() throws {
        guard activeFD >= 0, Self.regular(activeFD, owner: owner), namedFileMatchesDescriptor() else {
            throw ExternalLeaseFailure.journalFailed
        }
        guard unlinkat(directoryFD, "active", 0) == 0 else { throw ExternalLeaseFailure.journalFailed }
        let fd = activeFD; activeFD = -1; close(fd)
        guard fsync(directoryFD) == 0 else { throw ExternalLeaseFailure.journalFailed }
    }
    /// Reads only our bounded private marker. No material from it can authorize
    /// RTM_DELETE or recreate a native receipt after process/observation loss.
    public func auditCandidates() throws -> [ExternalLeaseRoute] {
        guard activeFD < 0 else { throw ExternalLeaseFailure.invalidState }
        let fd = openat(directoryFD, "active", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return [] }
        guard fd >= 0, Self.regular(fd, owner: owner) else {
            if fd >= 0 { close(fd) }; throw ExternalLeaseFailure.journalFailed
        }
        activeFD = fd
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0, info.st_size <= Self.fileLimit else { throw ExternalLeaseFailure.journalFailed }
        var bytes = [UInt8](repeating: 0, count: Self.fileLimit + 1); var used = 0
        while used < bytes.count {
            let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!.advanced(by: used), $0.count - used) }
            if n == 0 { break }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ExternalLeaseFailure.journalFailed }
            used += n
        }
        guard used <= Self.fileLimit, let newline = bytes.prefix(used).firstIndex(of: 10), newline <= Self.headerLimit else {
            throw ExternalLeaseFailure.journalFailed
        }
        do {
            let header = try JSONDecoder().decode(Header.self, from: Data(bytes.prefix(newline)))
            guard header.schema == Self.schema, (1...maximum).contains(header.routes.count),
                  Set(header.routes).count == header.routes.count,
                  header.routes.allSatisfy({ (24...32).contains($0.destination.prefixLength) &&
                      (1...32).contains($0.interface.utf8.count) && $0.interface.utf8.allSatisfy {
                          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
                      } }) else { throw ExternalLeaseFailure.journalFailed }
            count = header.routes.count; auditedRoutes = header.routes
            return header.routes
        } catch { throw ExternalLeaseFailure.journalFailed }
    }
    /// `marked`: only rows with our PROTO2 mark can be ours. We never write one without it,
    /// so a row of another program at the same place says that ours is gone (ADR-EX-INT-20).
    public func clearAuditedAbsence(routes: [ExternalLeaseRoute], observation: ExternalObservation,
                                    uptime: TimeInterval, marked: Bool = false) throws {
        try observation.checkFresh(now: uptime)
        guard activeFD >= 0, auditedRoutes == routes, count == routes.count, !routes.isEmpty,
              routes.allSatisfy({ item in !observation.routes.contains { row in
                  (!marked || row.flags.contains("2")) && row.destination.prefixLength >= item.destination.prefixLength && item.destination.contains(row.destination.networkAddress)
              } }) else { throw ExternalLeaseFailure.recoveryRequired }
        try finish() // Removes only the audit marker, never a kernel route.
    }
    private func namedFileMatchesDescriptor() -> Bool {
        var opened = stat(), named = stat()
        return fstat(activeFD, &opened) == 0 && fstatat(directoryFD, "active", &named, AT_SYMLINK_NOFOLLOW) == 0 &&
            opened.st_dev == named.st_dev && opened.st_ino == named.st_ino && named.st_nlink == 1 &&
            named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && named.st_uid == owner
    }
    private static func regular(_ fd: Int32, owner: uid_t) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
            info.st_uid == owner && info.st_nlink == 1 && info.st_mode & 0o777 == 0o600
    }
    private func writeAll(_ data: Data, to fd: Int32) throws {
        var done = 0
        while done < data.count {
            let n = data.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: done), $0.count - done) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ExternalLeaseFailure.journalFailed }
            done += n
        }
    }
}
