import Darwin
import Foundation

package struct UpdateNowRequest: Codable, Equatable, Sendable {
    package enum Action: String, Codable, Sendable {
        case check
        case start
        case join
        case cancel
    }

    package static let lifetime: TimeInterval = 15

    package func isFresh(at now: Date) -> Bool {
        abs(now.timeIntervalSince(requestedAt)) <= Self.lifetime
    }

    package var id: UUID
    package var action: Action
    package var requestedAt: Date
    package var launchID: UUID
    package var session: UUID?
    package var historyBefore: Date?

    package init(
        id: UUID = UUID(),
        action: Action,
        requestedAt: Date,
        launchID: UUID,
        session: UUID? = nil,
        historyBefore: Date? = nil
    ) {
        self.id = id
        self.action = action
        self.requestedAt = requestedAt
        self.launchID = launchID
        self.session = session
        self.historyBefore = historyBefore
    }
}

package struct UpdateNowBox: Sendable {
    package enum Withdrawal: Equatable, Sendable {
        case withdrawn
        case taken
        case uncertain
    }

    package struct Taken: Equatable, Sendable {
        package var fresh: [UpdateNowRequest]
        package var expired: [UpdateNowRequest]

        package init(fresh: [UpdateNowRequest] = [], expired: [UpdateNowRequest] = []) {
            self.fresh = fresh
            self.expired = expired
        }
    }

    package static let folderName = "update-requests"
    package static let lockName = "lock"
    package static let sizeLimit = 4_096
    package static let lockWait: TimeInterval = 2

    package let folder: URL

    package init(dataDirectory: URL) {
        folder = dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    package func post(_ request: UpdateNowRequest) throws {
        try prepareFolder()
        let data = try JSONEncoder().encode(request)
        guard data.count <= Self.sizeLimit else { throw POSIXError(.EFBIG) }
        let temporary = path(request.id, Self.partial)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw Self.failure() }
        errno = 0
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        let saved =
            written == data.count && fsync(descriptor) == 0
            && rename(temporary, path(request.id, Self.posted)) == 0
        let failure = Self.failure()
        close(descriptor)
        guard saved else {
            unlink(temporary)
            throw failure
        }
    }

    package func withdraw(_ id: UUID, waiting limit: TimeInterval = lockWait) -> Withdrawal {
        guard let held = lock(waiting: limit) else { return .uncertain }
        defer { unlock(held) }
        if unlink(path(id, Self.posted)) == 0 { return .withdrawn }
        return errno == ENOENT ? .taken : .uncertain
    }

    package func take(launch: UUID, now: Date) -> Taken {
        take(launch: launch) { now }
    }

    package func take(launch: UUID, clock: () -> Date) -> Taken {
        guard let held = lock(waiting: 0) else { return Taken() }
        defer { unlock(held) }
        var taken = Taken()
        for (id, suffix) in ownNames() {
            let file = path(id, suffix)
            guard isOwnFile(file) else { continue }
            guard suffix == Self.posted else {
                removeIfStale(file, now: clock())
                continue
            }
            let claimed = path(id, Self.claimed)
            guard rename(file, claimed) == 0 else { continue }
            defer { unlink(claimed) }
            let claimedAt = clock()
            guard let request = read(claimed), request.id == id, request.launchID == launch
            else { continue }
            if request.isFresh(at: claimedAt) {
                taken.fresh.append(request)
            } else {
                taken.expired.append(request)
            }
        }
        let order: (UpdateNowRequest, UpdateNowRequest) -> Bool = {
            ($0.requestedAt, $0.id.uuidString) < ($1.requestedAt, $1.id.uuidString)
        }
        taken.fresh.sort(by: order)
        taken.expired.sort(by: order)
        return taken
    }

    package func clear() {
        guard let held = lock(waiting: 0) else { return }
        defer { unlock(held) }
        for (id, suffix) in ownNames() where isOwnFile(path(id, suffix)) {
            unlink(path(id, suffix))
        }
    }

    private func lock(waiting limit: TimeInterval) -> Int32? {
        guard isPrivateFolder() else { return nil }
        let descriptor = open(
            folder.appendingPathComponent(Self.lockName).path,
            O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid()
        else {
            close(descriptor)
            return nil
        }
        let deadline = Date().addingTimeInterval(limit)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else {
                close(descriptor)
                return nil
            }
            usleep(2_000)
        }
        return descriptor
    }

    private func unlock(_ descriptor: Int32) {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    private static func owns(_ name: String) -> (UUID, String)? {
        for suffix in [posted, partial, claimed] where name.hasSuffix(suffix) {
            let stem = String(name.dropLast(suffix.count))
            guard let id = UUID(uuidString: stem), id.uuidString == stem else { return nil }
            return (id, suffix)
        }
        return nil
    }

    private static let posted = ".json"
    private static let partial = ".tmp"
    private static let claimed = ".taken"

    private func ownNames() -> [(UUID, String)] {
        guard isPrivateFolder(),
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.compactMap(Self.owns)
    }

    private func path(_ id: UUID, _ suffix: String) -> String {
        folder.appendingPathComponent(id.uuidString + suffix).path
    }

    private func prepareFolder() throws {
        if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw Self.failure() }
        guard isPrivateFolder() else { throw POSIXError(.ENOTDIR) }
    }

    private func isPrivateFolder() -> Bool {
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
            && info.st_mode & 0o077 == 0
    }

    private func isOwnFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_uid == getuid()
    }

    private func read(_ path: String) -> UpdateNowRequest? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size <= Self.sizeLimit, info.st_uid == getuid()
        else { return nil }
        var buffer = [UInt8](repeating: 0, count: Self.sizeLimit + 1)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0, count <= Self.sizeLimit else { return nil }
        return try? JSONDecoder().decode(UpdateNowRequest.self, from: Data(buffer.prefix(count)))
    }

    private func removeIfStale(_ path: String, now: Date) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        let changed = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        guard now.timeIntervalSince(changed) > 2 * UpdateNowRequest.lifetime else { return }
        unlink(path)
    }

    private static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
