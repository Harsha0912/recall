import CryptoKit
import Foundation
import RecallCore

struct BackupDeletion: Codable, Equatable, Sendable {
    static let largestFile: Int64 = 16 * 1024 * 1024
    private static let magic = Data("RCLD".utf8)
    private static let version: UInt8 = 1
    private static let purpose = Data("recall backup deletion 1".utf8)

    var line: UUID
    var number: Int
    var start: Double
    var end: Double
    var earliest: Double?
    var moments: [UUID]
    var restoredFrom: BackupLine.Source?

    var range: (from: Date, to: Date) {
        (Date(timeIntervalSince1970: start), Date(timeIntervalSince1970: end))
    }

    func isSame(as other: BackupDeletion) -> Bool {
        var other = other
        other.restoredFrom = restoredFrom
        return self == other
    }

    func sealed(with keys: RecoveryKeys) throws -> Data {
        let header = Self.magic + Data([Self.version])
        let box = try AES.GCM.seal(
            JSONEncoder().encode(self),
            using: Self.key(from: keys),
            nonce: AES.GCM.Nonce(),
            authenticating: header
        )
        guard let sealed = box.combined else { throw HistoryBackupError.damaged }
        return header + sealed
    }

    static func open(_ data: Data, with keys: RecoveryKeys) throws -> BackupDeletion {
        let header = magic + Data([version])
        guard Data(data.prefix(header.count)) == header else {
            throw HistoryBackupError.deletionsUnreadable
        }
        do {
            let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(header.count)))
            let plain = try AES.GCM.open(box, using: key(from: keys), authenticating: header)
            return try JSONDecoder().decode(Self.self, from: plain)
        } catch {
            throw HistoryBackupError.deletionsUnreadable
        }
    }

    private static func key(from keys: RecoveryKeys) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: keys.database),
            info: purpose,
            outputByteCount: 32
        )
    }
}

extension RecallDatabase {
    public func hasDeletionsWaitingForBackup() throws -> Bool {
        try !deletionsWaitingForBackup().isEmpty
    }

    func recordedLine() throws -> BackupLine? {
        try database.locked { try BackupLine.read(from: database) }
    }

    func recordDeletionForBackup(from start: Date, to end: Date) throws -> Bool {
        guard let line = try BackupLine.read(from: database) else { return false }
        let earliest = try moments.earliest(overlapping: start, end)
        let copies = try earliest.map { try moments.copies(reaching: $0) } ?? []
        try saveDeletion(
            BackupDeletion(
                line: line.id,
                number: line.deletions + 1,
                start: start.timeIntervalSince1970,
                end: end.timeIntervalSince1970,
                earliest: earliest?.timeIntervalSince1970,
                moments: try moments.startedEarlier(than: start, overlapping: end) + copies
            )
        )
        return true
    }

    func saveDeletion(_ deletion: BackupDeletion) throws {
        let insert = try database.prepare(
            """
            INSERT INTO backup_deletions (number, started_at, ended_at, earliest_at, moments)
            VALUES (?, ?, ?, ?, ?)
            """
        )
        try insert.bind(deletion.number, at: 1)
        try insert.bind(deletion.start as Double?, at: 2)
        try insert.bind(deletion.end as Double?, at: 3)
        try insert.bind(deletion.earliest, at: 4)
        try insert.bind(JSONEncoder().encode(deletion.moments), at: 5)
        _ = try insert.step()
        let update = try database.prepare("UPDATE backup_line SET deletions = ?")
        try update.bind(deletion.number, at: 1)
        _ = try update.step()
    }

    func deletionsWaitingForBackup() throws -> [BackupDeletion] {
        try database.locked {
            guard let line = try BackupLine.read(from: database) else { return [] }
            let rows = try database.prepare(
                """
                SELECT number, started_at, ended_at, earliest_at, moments
                FROM backup_deletions ORDER BY number
                """
            )
            var deletions: [BackupDeletion] = []
            while try rows.step() {
                deletions.append(
                    BackupDeletion(
                        line: line.id,
                        number: rows.int(at: 0),
                        start: rows.double(at: 1),
                        end: rows.double(at: 2),
                        earliest: rows.isNull(at: 3) ? nil : rows.double(at: 3),
                        moments: try JSONDecoder().decode([UUID].self, from: rows.data(at: 4)),
                        restoredFrom: line.restoredFrom
                    )
                )
            }
            return deletions
        }
    }

    func forgetDeletions(coveredBy line: BackupLine) throws {
        try inTransaction {
            guard try BackupLine.read(from: database)?.id == line.id else { return }
            let delete = try database.prepare("DELETE FROM backup_deletions WHERE number <= ?")
            try delete.bind(line.deletions, at: 1)
            _ = try delete.step()
        }
    }

    func replay(_ deletion: BackupDeletion) throws {
        try inTransaction {
            try deleteVideo(showing: deletion.moments)
            try moments.delete(deletion.moments)
            if let earliest = deletion.earliest {
                _ = try deleteCopies(
                    from: Date(timeIntervalSince1970: earliest),
                    to: .distantFuture
                )
            }
        }
        let range = deletion.range
        guard try deleteRecords(from: range.from, to: range.to).purged else {
            throw HistoryBackupError.deletionUnfinished
        }
    }

    private func deleteVideo(showing copies: [UUID]) throws {
        let delete = try database.prepare(
            """
            DELETE FROM video_segments WHERE id IN (
                SELECT frames.video_segment_id FROM frames
                JOIN moments ON moments.rowid = frames.moment_rowid
                WHERE moments.id = ?1 AND moments.bundle_id = '\(OwnApp.bundleID)'
            )
            """
        )
        for id in copies {
            try delete.reset()
            try delete.bind(id.uuidString, at: 1)
            _ = try delete.step()
        }
    }
}

extension MomentStore {
    func startedEarlier(than start: Date, overlapping end: Date) throws -> [UUID] {
        try ids(overlapping: start, end, where: "timestamp < ?1")
    }

    func copies(reaching earliest: Date) throws -> [UUID] {
        try ids(
            overlapping: earliest,
            .distantFuture,
            where: "timestamp < ?1 AND bundle_id = '\(OwnApp.bundleID)'"
        )
    }

    private func ids(overlapping start: Date, _ end: Date, where condition: String) throws
        -> [UUID]
    {
        try database.locked {
            let rows = try database.prepare(
                "SELECT id FROM moments WHERE \(Self.overlapsSQL) AND \(condition)"
            )
            try TimeRange.bind(start, end, to: rows)
            var ids: [UUID] = []
            while try rows.step() {
                guard let id = rows.string(at: 0).flatMap(UUID.init) else {
                    throw StorageError.corruptRow("moment")
                }
                ids.append(id)
            }
            return ids
        }
    }

    func delete(_ ids: [UUID]) throws {
        try database.locked {
            let delete = try database.prepare("DELETE FROM moments WHERE id = ?")
            for id in ids {
                try delete.reset()
                try delete.bind(id.uuidString, at: 1)
                _ = try delete.step()
            }
        }
    }
}
