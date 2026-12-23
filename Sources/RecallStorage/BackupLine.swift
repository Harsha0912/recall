import CryptoKit
import Darwin
import Foundation
import SQLCipher

struct BackupLine: Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        var line: UUID
        var backup: UUID
    }

    var id: UUID
    var place: String
    var deletions = 0
    var restoredFrom: Source?

    private static let tables = """
        CREATE TABLE IF NOT EXISTS backup_line (
            only INTEGER PRIMARY KEY CHECK (only = 1),
            line TEXT NOT NULL,
            place TEXT NOT NULL,
            deletions INTEGER NOT NULL,
            source_line TEXT,
            source_backup TEXT
        );
        CREATE TABLE IF NOT EXISTS backup_started (
            position INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            deletions INTEGER
        );
        CREATE TABLE IF NOT EXISTS backup_deletions (
            number INTEGER PRIMARY KEY,
            started_at REAL NOT NULL,
            ended_at REAL NOT NULL,
            deleted BLOB NOT NULL
        );
        DELETE FROM backup_started;
        DELETE FROM backup_deletions;
        """

    static let names = ["backup_line", "backup_started", "backup_deletions"]

    static func isDamaged(at url: URL, key: Data) -> Bool {
        isDamagedTwice { looksDamaged(at: url, key: key) }
    }

    static func isDamagedTwice(_ look: () -> Bool) -> Bool {
        look() && look()
    }

    private static func looksDamaged(at url: URL, key: Data) -> Bool {
        do {
            let database = try Database(url: url, key: key, creates: false)
            for table in names where try Schema.hasTable(table, in: database) {
                let check = try database.prepare("PRAGMA integrity_check(\(table))")
                while try check.step() {
                    guard check.string(at: 0) == "ok" else { return true }
                }
            }
            return false
        } catch StorageError.sqlite(let code, _) {
            return [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xff)
        } catch {
            return false
        }
    }

    static func requireWhole(in database: Database) throws {
        guard !database.hasDamagedBackupTables else {
            throw HistoryBackupError.tablesDamaged
        }
    }

    static func read(from database: Database) throws -> BackupLine? {
        guard try Schema.hasTable("backup_line", in: database) else { return nil }
        try requireWhole(in: database)
        let row = try database.prepare(
            "SELECT line, place, source_line, source_backup, deletions FROM backup_line"
        )
        guard try row.step() else { return nil }
        guard let id = row.string(at: 0).flatMap(UUID.init), let place = row.string(at: 1) else {
            throw StorageError.corruptRow("backup line")
        }
        let deletions = row.int(at: 4)
        guard let line = row.optionalString(at: 2).flatMap(UUID.init),
            let backup = row.optionalString(at: 3).flatMap(UUID.init)
        else { return BackupLine(id: id, place: place, deletions: deletions) }
        return BackupLine(
            id: id,
            place: place,
            deletions: deletions,
            restoredFrom: Source(line: line, backup: backup)
        )
    }

    static func start(
        in database: Database,
        at file: URL,
        restoredFrom source: Source? = nil
    ) throws {
        try database.execute(tables)
        let insert = try database.prepare(
            """
            INSERT OR REPLACE INTO backup_line (only, line, place, deletions, source_line, source_backup)
            VALUES (1, ?, ?, 0, ?, ?)
            """
        )
        try insert.bind(UUID().uuidString, at: 1)
        try insert.bind(place(of: file), at: 2)
        try insert.bind(source?.line.uuidString, at: 3)
        try insert.bind(source?.backup.uuidString, at: 4)
        _ = try insert.step()
    }

    static func place(of file: URL) throws -> String {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var host = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var wait = timespec(tv_sec: 5, tv_nsec: 0)
        let status = withUnsafeMutableBytes(of: &host) { bytes in
            bytes.bindMemory(to: UInt8.self).baseAddress.map { gethostuuid($0, &wait) } ?? -1
        }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let born = info.st_birthtimespec
        let text = "\(UUID(uuid: host).uuidString) \(info.st_ino) \(born.tv_sec) \(born.tv_nsec)"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

package struct SavedRecording: Sendable {
    package let file: String
    package let bytes: Int
    package let startedAt: Date
    package let endedAt: Date
}

extension RecallDatabase {
    func backupLine(
        mayStart: () throws -> Void = {},
        added: () throws -> Void = {}
    ) throws -> BackupLine {
        try inTransaction {
            let line = try BackupLine.read(from: database)
            if let line, try line.place == BackupLine.place(of: fileURL) { return line }
            if line == nil { try mayStart() }
            let started = try startLine(after: line)
            try added()
            return started
        }
    }

    @discardableResult
    func removeBackupTables(
        ifNothingDeletedAfter sent: Int? = nil,
        dropped: () throws -> Void = {}
    ) throws -> Bool {
        try inTransaction {
            if let sent, let line = try BackupLine.read(from: database), line.deletions > sent {
                return false
            }
            try database.execute(
                """
                DROP TABLE IF EXISTS backup_line;
                DROP TABLE IF EXISTS backup_started;
                DROP TABLE IF EXISTS backup_deletions;
                """
            )
            try dropped()
            return true
        }
    }

    func leaveSharedLine() throws -> BackupLine {
        try inTransaction {
            guard let line = try BackupLine.read(from: database) else {
                throw StorageError.corruptRow("backup line")
            }
            return try startLine(after: line)
        }
    }

    @discardableResult
    func noteBackupStarted(_ id: UUID, after newest: Int = 0) throws -> Int {
        try inTransaction {
            let number = max(newest, try highestBackupNumber()) + 1
            let insert = try database.prepare(
                "INSERT INTO backup_started (position, id) VALUES (?, ?)"
            )
            try insert.bind(number, at: 1)
            try insert.bind(id.uuidString, at: 2)
            _ = try insert.step()
            return number
        }
    }

    func highestBackupNumber() throws -> Int {
        try database.locked {
            try BackupLine.requireWhole(in: database)
            let last = try database.prepare("SELECT max(position) FROM backup_started")
            guard try last.step() else { throw StorageError.corruptRow("backup") }
            return last.int(at: 0)
        }
    }

    func noteBackupFinished(_ id: UUID, covering deletions: Int) throws {
        try inTransaction {
            let update = try database.prepare(
                "UPDATE backup_started SET deletions = ?2 WHERE id = ?1"
            )
            try update.bind(id.uuidString, at: 1)
            try update.bind(deletions, at: 2)
            _ = try update.step()
        }
    }

    public func hasDeletionsNewerThanLastBackup() throws -> Bool {
        try database.locked {
            let covered = try lastFinishedBackup()?.deletions ?? 0
            return try hasUnrecordedDeletion()
                || deletionsWaitingForBackup().contains {
                    $0.number > covered && !$0.namesOnlyItsRows
                }
        }
    }

    func holdsNothingDeleted(since line: BackupLine) throws -> Bool {
        try database.locked {
            guard var now = try BackupLine.read(from: database) else { return false }
            guard now != line else { return true }
            now.deletions -= try deletionsWaitingForBackup().count {
                $0.number > line.deletions && $0.namesOnlyItsRows
            }
            return now == line
        }
    }

    package func hasUnrecordedDeletion() throws -> Bool {
        try database.locked {
            guard let line = try BackupLine.read(from: database) else { return false }
            let covered = try lastFinishedBackup()?.deletions ?? 0
            let recorded = try deletionsWaitingForBackup().count { $0.number > covered }
            return line.deletions - covered > recorded
        }
    }

    func mayHaveBackup(coveringFewerDeletionsThan count: Int) throws -> Bool {
        try database.locked {
            try BackupLine.requireWhole(in: database)
            let row = try database.prepare(
                "SELECT 1 FROM backup_started WHERE deletions < ? LIMIT 1"
            )
            try row.bind(count, at: 1)
            return try row.step()
        }
    }

    func startedBackups() throws -> [UUID] {
        try database.locked { try readStartedBackups() }
    }

    func finishedBackups() throws -> [UUID] {
        try database.locked { try readStartedBackups(where: "deletions >= 0") }
    }

    func backupsThatMayBeWhole() throws -> [UUID] {
        try database.locked { try readStartedBackups(where: "deletions IS NOT NULL") }
    }

    func noteManifestIsNext(_ id: UUID) throws {
        try noteBackupFinished(id, covering: -1)
    }

    func forgetBackups(except kept: Set<UUID>) throws {
        try inTransaction {
            let highest = try highestBackupNumber()
            let retire = try database.prepare(
                "UPDATE backup_started SET deletions = NULL WHERE id = ?1 AND position = ?2"
            )
            let delete = try database.prepare(
                "DELETE FROM backup_started WHERE id = ?1 AND position < ?2"
            )
            for id in try readStartedBackups() where !kept.contains(id) {
                for change in [retire, delete] {
                    try change.reset()
                    try change.bind(id.uuidString, at: 1)
                    try change.bind(highest, at: 2)
                    _ = try change.step()
                }
            }
        }
    }

    package func currentBackupLine() throws -> (id: UUID, source: UUID?)? {
        guard let line = try recordedLine(), try line.place == BackupLine.place(of: fileURL) else {
            return nil
        }
        return (line.id, line.restoredFrom?.line)
    }

    package func hasBackupInThisLine() throws -> Bool {
        try currentBackupLine() != nil && !finishedBackups().isEmpty
    }

    package func finishedRecordings(before cutoff: Date) throws -> [SavedRecording] {
        let all =
            try video.segments(from: .distantPast, to: cutoff).map {
                SavedRecording(
                    file: $0.file,
                    bytes: $0.bytes,
                    startedAt: $0.startedAt,
                    endedAt: $0.endedAt
                )
            }
            + audioSegments.segments(from: .distantPast, to: cutoff).map {
                SavedRecording(
                    file: $0.file,
                    bytes: $0.bytes,
                    startedAt: $0.startedAt,
                    endedAt: $0.endedAt
                )
            }
        return all.filter { $0.endedAt < cutoff }
            .sorted { ($0.endedAt, $0.file) < ($1.endedAt, $1.file) }
    }

    package func madeEveryBackup(in names: [String], owner fingerprint: Data) throws -> Bool {
        guard let line = try recordedLine() else { return false }
        let own = BackupNames(owner: fingerprint, line: line.id)
        let started = Set(try startedBackups())
        return names.allSatisfy { name in
            if let backup = own.backupID(ofManifest: name) { return started.contains(backup) }
            return (own.parseDeletion(name)?.number ?? 0) <= line.deletions
        }
    }

    package func restoredManifests(in names: [String], owner fingerprint: Data) throws
        -> (manifest: String, others: OtherBackups)?
    {
        guard let source = try recordedLine()?.restoredFrom else { return nil }
        let old = BackupNames(owner: fingerprint, line: source.line)
        return (
            old.manifest(source.backup), old.otherBackups(in: names, besides: source.backup)
        )
    }

    package func restoredBackup() throws -> UUID? { try recordedLine()?.restoredFrom?.backup }

    func usedBytes() throws -> Int64 {
        try database.locked {
            func value(_ name: String) throws -> Int64 {
                let row = try database.prepare("PRAGMA \(name)")
                return try row.step() ? row.int64(at: 0) : 0
            }
            return try (value("page_count") - value("freelist_count")) * value("page_size")
        }
    }

    package func storedBytes() -> Int64 {
        ["", "-wal"].reduce(0) { total, suffix in
            let found = try? FileManager.default.attributesOfItem(atPath: fileURL.path + suffix)
            return total + ((found?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    package func forgetRestoredBackup() throws {
        try inTransaction {
            try database.execute(
                "UPDATE backup_line SET source_line = NULL, source_backup = NULL"
            )
        }
    }

    private func startLine(after line: BackupLine?) throws -> BackupLine {
        var source = line?.restoredFrom
        var covered = 0
        if let line, let last = try lastFinishedBackup() {
            source = BackupLine.Source(line: line.id, backup: last.id)
            covered = last.deletions
        }
        let waiting = try deletionsWaitingForBackup().filter { $0.number > covered }
        let isIncomplete = try hasUnrecordedDeletion()
        try BackupLine.start(in: database, at: fileURL, restoredFrom: source)
        if isIncomplete { try countUnrecordedDeletion() }
        for (index, var deletion) in waiting.enumerated() {
            deletion.number = index + (isIncomplete ? 2 : 1)
            try saveDeletion(deletion)
        }
        guard let started = try BackupLine.read(from: database) else {
            throw StorageError.corruptRow("backup line")
        }
        return started
    }

    private func lastFinishedBackup() throws -> (id: UUID, deletions: Int)? {
        try BackupLine.requireWhole(in: database)
        let row = try database.prepare(
            """
            SELECT id, deletions FROM backup_started
            WHERE deletions >= 0 ORDER BY position DESC LIMIT 1
            """
        )
        guard try row.step() else { return nil }
        guard let id = row.string(at: 0).flatMap(UUID.init) else {
            throw StorageError.corruptRow("backup")
        }
        return (id, row.int(at: 1))
    }

    private func readStartedBackups(where condition: String = "1") throws -> [UUID] {
        try BackupLine.requireWhole(in: database)
        let rows = try database.prepare(
            "SELECT id FROM backup_started WHERE \(condition) ORDER BY position"
        )
        var ids: [UUID] = []
        while try rows.step() {
            guard let id = rows.string(at: 0).flatMap(UUID.init) else {
                throw StorageError.corruptRow("backup")
            }
            ids.append(id)
        }
        return ids
    }
}
