import CryptoKit
import Darwin
import Foundation

struct BackupLine: Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        var line: UUID
        var backup: UUID
    }

    var id: UUID
    var place: String
    var restoredFrom: Source?

    private static let tables = """
        CREATE TABLE IF NOT EXISTS backup_line (
            only INTEGER PRIMARY KEY CHECK (only = 1),
            line TEXT NOT NULL,
            place TEXT NOT NULL,
            source_line TEXT,
            source_backup TEXT
        );
        CREATE TABLE IF NOT EXISTS backup_started (
            position INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            finished INTEGER NOT NULL DEFAULT 0
        );
        DELETE FROM backup_started;
        """

    static func read(from database: Database) throws -> BackupLine? {
        guard try Schema.hasTable("backup_line", in: database) else { return nil }
        let row = try database.prepare(
            "SELECT line, place, source_line, source_backup FROM backup_line"
        )
        guard try row.step() else { return nil }
        guard let id = row.string(at: 0).flatMap(UUID.init), let place = row.string(at: 1) else {
            throw StorageError.corruptRow("backup line")
        }
        guard let line = row.optionalString(at: 2).flatMap(UUID.init),
            let backup = row.optionalString(at: 3).flatMap(UUID.init)
        else { return BackupLine(id: id, place: place) }
        return BackupLine(
            id: id,
            place: place,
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
            INSERT OR REPLACE INTO backup_line (only, line, place, source_line, source_backup)
            VALUES (1, ?, ?, ?, ?)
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

extension RecallDatabase {
    func backupLine() throws -> BackupLine {
        try inTransaction {
            let line = try BackupLine.read(from: database)
            if let line, try line.place == BackupLine.place(of: fileURL) { return line }
            return try startLine(after: line)
        }
    }

    func leaveSharedLine() throws -> BackupLine {
        try inTransaction { try startLine(after: BackupLine.read(from: database)) }
    }

    @discardableResult
    func noteBackupStarted(_ id: UUID, after newest: Int = 0) throws -> Int {
        try inTransaction {
            let last = try database.prepare("SELECT max(position) FROM backup_started")
            guard try last.step() else { throw StorageError.corruptRow("backup") }
            let number = max(newest, last.int(at: 0)) + 1
            let insert = try database.prepare(
                "INSERT INTO backup_started (position, id) VALUES (?, ?)"
            )
            try insert.bind(number, at: 1)
            try insert.bind(id.uuidString, at: 2)
            _ = try insert.step()
            return number
        }
    }

    func noteBackupFinished(_ id: UUID) throws {
        try inTransaction {
            let update = try database.prepare(
                "UPDATE backup_started SET finished = 1 WHERE id = ?"
            )
            try update.bind(id.uuidString, at: 1)
            _ = try update.step()
        }
    }

    func startedBackups() throws -> [UUID] {
        try database.locked { try startedBackups(finishedOnly: false) }
    }

    func forgetBackups(except kept: Set<UUID>) throws {
        try inTransaction {
            let delete = try database.prepare("DELETE FROM backup_started WHERE id = ?")
            for id in try startedBackups(finishedOnly: false) where !kept.contains(id) {
                try delete.reset()
                try delete.bind(id.uuidString, at: 1)
                _ = try delete.step()
            }
        }
    }

    func forgetRestoredBackup() throws {
        try inTransaction {
            try database.execute(
                "UPDATE backup_line SET source_line = NULL, source_backup = NULL"
            )
        }
    }

    private func startLine(after line: BackupLine?) throws -> BackupLine {
        var source = line?.restoredFrom
        if let line, let last = try startedBackups(finishedOnly: true).last {
            source = BackupLine.Source(line: line.id, backup: last)
        }
        try BackupLine.start(in: database, at: fileURL, restoredFrom: source)
        guard let started = try BackupLine.read(from: database) else {
            throw StorageError.corruptRow("backup line")
        }
        return started
    }

    private func startedBackups(finishedOnly: Bool) throws -> [UUID] {
        let rows = try database.prepare(
            "SELECT id FROM backup_started WHERE finished >= ? ORDER BY position"
        )
        try rows.bind(finishedOnly ? 1 : 0, at: 1)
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
