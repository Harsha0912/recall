import Darwin
import Foundation

package enum SessionKind: String, Codable, Sendable {
    case mcp
    case visualRelay = "mcp-visual"
}

package struct SessionRecord: Codable, Equatable, Sendable {
    package let id: UUID
    package let kind: SessionKind
    package let pid: Int32
    package let started: Date
    package let boot: String
}

package struct SessionStop: Codable, Equatable, Sendable {
    package enum Reason: String, Codable, Sendable { case quit, update }

    package static let grace: TimeInterval = 10
    package static let closeLimit: TimeInterval = grace + 2
    package static let quitHold: TimeInterval = 30
    package static let longestHold: TimeInterval = 3600

    package let id: UUID
    package let reason: Reason
    package let requestedAt: Date
    package let boot: String
    package let holdUntil: Date

    package func isActive(boot current: String, now: Date) -> Bool {
        boot == current && now >= requestedAt.addingTimeInterval(-2) && now < holdUntil
            && holdUntil.timeIntervalSince(requestedAt) <= Self.longestHold
    }
}

package enum SessionDrain: Equatable, Sendable {
    case drained
    case remaining([SessionRecord])
}

package enum SessionFailure: Error, Equatable, Sendable {
    case unsafeFolder
    case unavailable
    case unverifiable
}

package struct SessionHost: Sendable {
    package var boot: String
    package var pid: Int32
    package var started: @Sendable (Int32) -> Date?

    package init(boot: String, pid: Int32, started: @escaping @Sendable (Int32) -> Date?) {
        self.boot = boot
        self.pid = pid
        self.started = started
    }

    package static let current = SessionHost(
        boot: bootSession(),
        pid: getpid(),
        started: { processStart($0) }
    )

    static func processStart(_ pid: Int32) -> Date? {
        guard case .running(_, let start) = UpdateProcessProbe.inspect(pid) else { return nil }
        return start
    }

    static func bootSession() -> String {
        var size = 0
        if sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 {
                return String(cString: buffer)
            }
        }
        var boot = timeval()
        var length = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 else { return "" }
        return "boottime-\(boot.tv_sec)-\(boot.tv_usec)"
    }
}

package enum RecallSessions {
    static let folderName = "sessions"
    static let stopName = "stop.json"
    static let suffix = ".session"
    static let pendingSuffix = ".pending"
    static let fileLimit = 4096
    static let pendingAge: TimeInterval = 60

    package static func folder(in data: URL) -> URL {
        data.appendingPathComponent(folderName, isDirectory: true)
    }

    package static func register(
        _ kind: SessionKind,
        in data: URL,
        host: SessionHost = .current
    ) throws -> SessionLease {
        let folder = try privateFolder(in: data)
        guard let started = host.started(host.pid) else { throw SessionFailure.unverifiable }
        let record = SessionRecord(
            id: UUID(),
            kind: kind,
            pid: host.pid,
            started: started,
            boot: host.boot
        )
        let name = record.id.uuidString
        let pending = folder.appendingPathComponent("." + name + pendingSuffix)
        let final = folder.appendingPathComponent(name + suffix)
        let fd = open(pending.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SessionFailure.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0,
            (try? FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                .write(contentsOf: JSONEncoder().encode(record))) != nil,
            rename(pending.path, final.path) == 0
        else {
            unlink(pending.path)
            close(fd)
            throw SessionFailure.unavailable
        }
        return SessionLease(record: record, url: final, fd: fd, data: data, host: host)
    }

    package static func live(in data: URL, host: SessionHost = .current) -> [SessionRecord] {
        let folder = Self.folder(in: data)
        guard isPrivate(folder),
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.sorted().compactMap { name in
            let url = folder.appendingPathComponent(name)
            if name.hasSuffix(suffix) { return inspect(url, host: host) }
            if name.hasPrefix("."), name.hasSuffix(pendingSuffix) { prunePending(url) }
            return nil
        }
    }

    package static func openCount(in data: URL, host: SessionHost = .current) -> Int? {
        let folder = Self.folder(in: data)
        var info = stat()
        if lstat(folder.path, &info) != 0 { return errno == ENOENT ? 0 : nil }
        guard isPrivate(folder),
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil
        else { return nil }
        return live(in: data, host: host).count
    }

    package static func activeStop(
        in data: URL,
        host: SessionHost = .current,
        now: Date = Date()
    ) -> SessionStop? {
        guard case let (stop, _)? = readStop(in: data), stop.isActive(boot: host.boot, now: now)
        else {
            return nil
        }
        return stop
    }

    @discardableResult
    package static func requestStop(
        _ reason: SessionStop.Reason,
        hold: TimeInterval,
        in data: URL,
        host: SessionHost = .current,
        now: Date = Date()
    ) throws -> SessionStop {
        let folder = try privateFolder(in: data)
        let until = now.addingTimeInterval(min(max(hold, 0), SessionStop.longestHold))
        var stop = SessionStop(
            id: UUID(),
            reason: reason,
            requestedAt: now,
            boot: host.boot,
            holdUntil: until
        )
        if let current = activeStop(in: data, host: host, now: now) {
            let merged: SessionStop.Reason =
                current.reason == .update || reason == .update ? .update : .quit
            let longest = current.requestedAt.addingTimeInterval(SessionStop.longestHold)
            let holdUntil = min(max(current.holdUntil, until), longest)
            guard merged != current.reason || holdUntil > current.holdUntil else {
                return current
            }
            stop = SessionStop(
                id: current.id,
                reason: merged,
                requestedAt: current.requestedAt,
                boot: current.boot,
                holdUntil: holdUntil
            )
        }
        try write(stop, in: folder)
        return stop
    }

    package static func clearStop(in data: URL, where matches: (SessionStop) -> Bool) {
        guard case let (stop, entry)? = readStop(in: data), matches(stop) else { return }
        let path = Self.folder(in: data).appendingPathComponent(stopName).path
        var now = stat()
        guard lstat(path, &now) == 0, now.st_dev == entry.st_dev, now.st_ino == entry.st_ino
        else { return }
        unlink(path)
    }

    package static func waitForDrain(
        in data: URL,
        timeout: TimeInterval,
        host: SessionHost = .current,
        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> SessionDrain {
        let deadline = ProcessInfo.processInfo.systemUptime + max(timeout, 0)
        while true {
            let open = live(in: data, host: host)
            if open.isEmpty { return .drained }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return .remaining(open) }
            pause(0.1)
        }
    }

    static func privateFolder(in data: URL) throws -> URL {
        let folder = Self.folder(in: data)
        guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else {
            throw SessionFailure.unavailable
        }
        guard isPrivate(folder) else { throw SessionFailure.unsafeFolder }
        return folder
    }

    static func isPrivate(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private static func inspect(_ url: URL, host: SessionHost) -> SessionRecord? {
        guard case let (fd, info)? = openOwnFile(url) else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            removeIfSame(url, info)
            flock(fd, LOCK_UN)
            return nil
        }
        guard errno == EWOULDBLOCK,
            let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
            let record = try? JSONDecoder().decode(SessionRecord.self, from: bytes),
            record.boot == host.boot, let started = host.started(record.pid),
            abs(started.timeIntervalSince(record.started)) < 0.001
        else { return nil }
        return record
    }

    private static func prunePending(_ url: URL) {
        guard case let (fd, info)? = openOwnFile(url) else { return }
        defer { close(fd) }
        let changed = Double(info.st_mtimespec.tv_sec)
        guard Date().timeIntervalSince1970 - changed > pendingAge,
            flock(fd, LOCK_EX | LOCK_NB) == 0
        else { return }
        removeIfSame(url, info)
        flock(fd, LOCK_UN)
    }

    private static func readStop(in data: URL) -> (SessionStop, stat)? {
        let folder = Self.folder(in: data)
        guard isPrivate(folder),
            case let (fd, info)? = openOwnFile(folder.appendingPathComponent(stopName))
        else { return nil }
        defer { close(fd) }
        guard let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
            let stop = try? JSONDecoder().decode(SessionStop.self, from: bytes)
        else { return nil }
        return (stop, info)
    }

    private static func write(_ stop: SessionStop, in folder: URL) throws {
        let bytes = try JSONEncoder().encode(stop)
        let pending = folder.appendingPathComponent(".stop-\(UUID().uuidString)\(pendingSuffix)")
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SessionFailure.unavailable }
        let written =
            (try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes))
            != nil
        close(fd)
        guard written, rename(pending.path, folder.appendingPathComponent(stopName).path) == 0
        else {
            unlink(pending.path)
            throw SessionFailure.unavailable
        }
    }

    private static func openOwnFile(_ url: URL) -> (Int32, stat)? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink == 1, info.st_size <= fileLimit
        else {
            close(fd)
            return nil
        }
        return (fd, info)
    }

    private static func removeIfSame(_ url: URL, _ opened: stat) {
        var now = stat()
        guard lstat(url.path, &now) == 0, now.st_dev == opened.st_dev, now.st_ino == opened.st_ino
        else { return }
        unlink(url.path)
    }
}
