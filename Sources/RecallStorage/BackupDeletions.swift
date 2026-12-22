import CryptoKit
import Foundation

struct BackupDeletion: Codable, Equatable, Sendable {
    static let largestFile: Int64 = 16 * 1024 * 1024
    private static let magic = Data("RCLD".utf8)
    private static let version: UInt8 = 1
    private static let purpose = Data("recall backup deletion 1".utf8)

    var line: UUID
    var number: Int
    var start: Double
    var end: Double
    var rows = DeletedRows()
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

    package func newestDeletionWaiting() throws -> String? {
        try deletionsWaitingForBackup().last.map { "\($0.line) \($0.number)" }
    }

    func recordedLine() throws -> BackupLine? {
        try database.locked { try BackupLine.read(from: database) }
    }

    func saveDeletion(_ deletion: BackupDeletion) throws {
        let insert = try database.prepare(
            """
            INSERT INTO backup_deletions (number, started_at, ended_at, deleted)
            VALUES (?, ?, ?, ?)
            """
        )
        try insert.bind(deletion.number, at: 1)
        try insert.bind(deletion.start as Double?, at: 2)
        try insert.bind(deletion.end as Double?, at: 3)
        try insert.bind(JSONEncoder().encode(deletion.rows), at: 4)
        _ = try insert.step()
        let update = try database.prepare("UPDATE backup_line SET deletions = ?")
        try update.bind(deletion.number, at: 1)
        _ = try update.step()
    }

    func deletionsWaitingForBackup() throws -> [BackupDeletion] {
        try database.locked {
            guard let line = try BackupLine.read(from: database) else { return [] }
            let rows = try database.prepare(
                "SELECT number, started_at, ended_at, deleted FROM backup_deletions ORDER BY number"
            )
            var deletions: [BackupDeletion] = []
            while try rows.step() {
                deletions.append(
                    BackupDeletion(
                        line: line.id,
                        number: rows.int(at: 0),
                        start: rows.double(at: 1),
                        end: rows.double(at: 2),
                        rows: try JSONDecoder().decode(
                            DeletedRows.self,
                            from: rows.data(at: 3)
                        ),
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
}
