import Darwin
import Foundation
import SQLCipher

public struct UpgradeProgress: Codable, Equatable, Sendable {
    public var toVersion: Int
    public var done: Int
    public var total: Int

    public init(toVersion: Int, done: Int, total: Int) {
        self.toVersion = toVersion
        self.done = done
        self.total = total
    }

    public var percent: Int {
        total > 0 ? min(100, done * 100 / total) : 0
    }

    public var line: String {
        "Upgrading the database: \(done) of \(total) moments (\(percent)%)"
    }
}

public struct DatabaseUpgrade: Sendable {
    public typealias Copy = @Sendable (URL, URL) throws -> Void

    public static let backupDays = 7
    static let backupInfix = "-backup-"
    static let progressSuffix = "-upgrading.json"

    public var now: @Sendable () -> Date
    public var copy: Copy
    public var freeBytes: @Sendable (URL) -> Int64?
    public var busyMilliseconds: Int32
    public var progress: @Sendable (UpgradeProgress) -> Void

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        copy: @escaping Copy = { try FileManager.default.copyItem(at: $0, to: $1) },
        freeBytes: @escaping @Sendable (URL) -> Int64? = { DatabaseUpgrade.availableBytes(in: $0) },
        busyMilliseconds: Int32 = 5_000,
        progress: @escaping @Sendable (UpgradeProgress) -> Void = { _ in }
    ) {
        self.now = now
        self.copy = copy
        self.freeBytes = freeBytes
        self.busyMilliseconds = busyMilliseconds
        self.progress = progress
    }

    func run(databaseURL: URL, key: Data) throws {
        let database: Database
        do {
            database = try Database(
                url: databaseURL,
                key: key,
                exclusive: true,
                creates: false,
                busyMilliseconds: busyMilliseconds
            )
        } catch StorageError.sqlite(let code, _) where code & 0xFF == SQLITE_BUSY {
            throw StorageError.databaseInUseDuringUpgrade(path: databaseURL.path)
        }
        try RecallDatabase.requireHistory(in: database, at: databaseURL)
        guard try BackupRetirement.pending(in: database) == nil else {
            throw BackupRetirement.Failure.incomplete
        }
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try makeBackup(of: databaseURL)
        let marker = Self.progressURL(for: databaseURL)
        defer { try? FileManager.default.removeItem(at: marker) }
        try Schema.migrate(database) { step in
            if let data = try? JSONEncoder().encode(step) {
                try? data.write(to: marker, options: .atomic)
            }
            progress(step)
        }
    }

    func makeBackup(of databaseURL: URL) throws {
        let fileManager = FileManager.default
        let base = databaseURL.path + Self.backupInfix + Self.stamp(now())
        let suffixes = ["", "-wal", "-shm"].filter {
            fileManager.fileExists(atPath: databaseURL.path + $0)
        }
        let size = suffixes.reduce(Int64(0)) { $0 + Self.fileSize(databaseURL.path + $1) }
        let directory = databaseURL.deletingLastPathComponent()
        if let free = freeBytes(directory), free < size * 2 {
            throw StorageError.upgradeBackupFailed(
                path: base,
                reason: "it needs about \(size * 2 / 1_000_000) MB free and the disk has "
                    + "\(free / 1_000_000) MB"
            )
        }
        var made: [String] = []
        do {
            for suffix in suffixes {
                let target = base + suffix
                if fileManager.fileExists(atPath: target) {
                    throw CocoaError(.fileWriteFileExists)
                }
                made.append(target)
                try copy(
                    URL(fileURLWithPath: databaseURL.path + suffix),
                    URL(fileURLWithPath: target)
                )
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
            }
        } catch {
            for path in made {
                try? fileManager.removeItem(atPath: path)
            }
            throw StorageError.upgradeBackupFailed(path: base, reason: "\(error)")
        }
    }

    public static func running(in directory: URL) -> UpgradeProgress? {
        let marker = progressURL(for: directory.appendingPathComponent(RecallDatabase.fileName))
        guard let data = try? Data(contentsOf: marker),
            let step = try? JSONDecoder().decode(UpgradeProgress.self, from: data),
            ProcessLock.schema.isHeld(in: directory)
        else { return nil }
        return step
    }

    public static func backups(in directory: URL) -> [(name: String, date: Date)] {
        (try? copies(in: directory)) ?? []
    }

    package static func copies(in directory: URL, includingSidecars: Bool = false) throws
        -> [(name: String, date: Date)]
    {
        try listBackups(in: directory, includingSidecars: includingSidecars).filter { copy in
            ["", "-wal", "-shm"].contains { suffix in
                var info = stat()
                let path = directory.appendingPathComponent(copy.name + suffix).path
                guard lstat(path, &info) == 0 else { return false }
                return info.st_mode & S_IFMT != S_IFREG || info.st_size > 0
            }
        }
    }

    package static func hasBackupFiles(in directory: URL) throws -> Bool {
        do {
            return try !copies(in: directory, includingSidecars: true).isEmpty
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch {
            throw BackupRetirement.Failure.unreadable
        }
    }

    package static func listBackups(in directory: URL, includingSidecars: Bool = false) throws
        -> [(name: String, date: Date)]
    {
        let prefix = RecallDatabase.fileName + backupInfix
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let formatter = stampFormatter()
        var seen: Set<String> = []
        return names.compactMap { file in
            guard file.hasPrefix(prefix) else { return nil }
            let sidecar = includingSidecars && (file.hasSuffix("-wal") || file.hasSuffix("-shm"))
            let name = sidecar ? String(file.dropLast(4)) : file
            let stamp = String(name.dropFirst(prefix.count))
            guard let date = formatter.date(from: stamp),
                !sidecar || formatter.string(from: date) == stamp,
                seen.insert(name).inserted
            else { return nil }
            return (name, date)
        }
        .sorted { $0.date < $1.date }
    }

    package static func expiredBackups(
        in directory: URL,
        now: Date,
        keeping isKept: (Date) -> Bool
    ) -> [String] {
        let kept = Set(backups(in: directory).filter { isKept($0.date) }.map(\.name))
        return expiredBackups(in: directory, now: now).filter { !kept.contains($0) }
    }

    public static func expiredBackups(in directory: URL, now: Date) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(backupDays) * 24 * 60 * 60)
        return ((try? listBackups(in: directory)) ?? []).filter { $0.date < cutoff }.map(\.name)
    }

    public static func removeBackup(named name: String, in directory: URL) throws {
        for suffix in ["", "-wal", "-shm"] {
            let url = directory.appendingPathComponent(name + suffix)
            if Darwin.unlink(url.path) != 0 {
                let code = errno
                if code != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        }
    }

    public static func removeAllBackups(in directory: URL) -> (removed: [String], errors: [String])
    {
        removeAllBackups(in: directory, includingOrphans: false)
    }

    static func removeAllBackups(in directory: URL, includingOrphans: Bool)
        -> (removed: [String], errors: [String])
    {
        let copies: [(name: String, date: Date)]
        do {
            copies = try listBackups(in: directory, includingSidecars: includingOrphans)
        } catch {
            return ([], ["Could not check for database copies from before an upgrade"])
        }
        var removed: [String] = []
        var errors: [String] = []
        for backup in copies {
            do {
                try removeBackup(named: backup.name, in: directory)
                removed.append(backup.name)
            } catch {
                errors.append("Could not delete a database copy (\(backup.name)): \(error)")
            }
        }
        return (removed, errors)
    }

    public static func journalBytes(in directory: URL, excludingLiveBytes live: Int64 = 0) -> Int64
    {
        let main = directory.appendingPathComponent(RecallDatabase.fileName).path
        let journal = fileSize(main + "-wal")
        let liveOnlyInJournal = max(0, live - fileSize(main))
        return max(0, journal - liveOnlyInJournal)
    }

    public static func backupBytes(in directory: URL) -> Int64 {
        bytes(of: backups(in: directory).map(\.name), in: directory)
    }

    package static func countedBytes(of copies: Set<String>, in directory: URL) -> Int64 {
        bytes(of: copies.subtracting(SafetyCopy.names(in: directory)), in: directory)
    }

    private static func bytes(of names: some Sequence<String>, in directory: URL) -> Int64 {
        names.reduce(0) { total, name in
            ["", "-wal", "-shm"].reduce(total) {
                $0 + fileSize(directory.appendingPathComponent(name + $1).path)
            }
        }
    }

    public static func availableBytes(in directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func reportWaiting(in directory: URL) {
        let marker = progressURL(for: directory.appendingPathComponent(RecallDatabase.fileName))
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        FileHandle.standardError.write(
            Data(
                "Another Recall process is upgrading the database. Waiting for it to finish.\n".utf8
            )
        )
    }

    static func progressURL(for databaseURL: URL) -> URL {
        URL(fileURLWithPath: databaseURL.path + progressSuffix)
    }

    static func stamp(_ date: Date) -> String {
        stampFormatter().string(from: date)
    }

    private static func stampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }

    private static func fileSize(_ path: String) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
