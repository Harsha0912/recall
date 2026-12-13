import CryptoKit
import Foundation
import RecallCore

package enum FindingWrite {
    case create(String)
    case correct(String, Int)
}

struct FindingStore {
    let db: Database
    let now: Date

    static let schema = """
        CREATE TABLE IF NOT EXISTS sources(
            id TEXT PRIMARY KEY, project TEXT NOT NULL, kind TEXT NOT NULL,
            body TEXT NOT NULL, expires REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS expiration ON sources(expires);
        CREATE TABLE IF NOT EXISTS findings(
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            project TEXT NOT NULL, id TEXT NOT NULL, revision INTEGER NOT NULL,
            source TEXT REFERENCES sources(id) ON DELETE CASCADE,
            author TEXT, body TEXT, preview TEXT, created REAL, request BLOB,
            current INTEGER NOT NULL DEFAULT 1,
            UNIQUE(project, author, request)
        );
        CREATE UNIQUE INDEX IF NOT EXISTS current_finding ON findings(id) WHERE current = 1;
        CREATE INDEX IF NOT EXISTS feed ON findings(project, sequence) WHERE current = 1;
        CREATE INDEX IF NOT EXISTS current_claim
            ON findings(project, author, body, sequence) WHERE current = 1;
        CREATE INDEX IF NOT EXISTS by_source ON findings(source);
        CREATE TRIGGER IF NOT EXISTS withdraw BEFORE DELETE ON sources
        BEGIN
            UPDATE findings SET current = 0 WHERE source = OLD.id;
            INSERT INTO findings(project, id, revision)
                SELECT project, id, max(revision) + 1 FROM findings WHERE source = OLD.id GROUP BY id;
        END;
        """

    static func validate(_ value: String, bytes: Int) throws {
        guard value.utf8.count <= bytes, !value.utf8.contains(0),
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw FindingError.invalid }
    }

    static func validateID(_ id: String) throws {
        guard id.utf8.count == 36, UUID(uuidString: id)?.uuidString == id else {
            throw FindingError.invalid
        }
    }

    func register(
        project: String,
        text: String,
        expires: Date,
        kind: FindingSourceKind
    ) throws -> String {
        guard expires > now, expires.timeIntervalSince1970.isFinite else {
            throw FindingError.invalid
        }
        let id = UUID().uuidString
        let insert = try db.prepare("INSERT INTO sources VALUES (?, ?, ?, ?, ?)")
        try insert.bind(id, at: 1)
        try insert.bind(project, at: 2)
        try insert.bind(kind.rawValue, at: 3)
        try insert.bind(text, at: 4)
        try insert.bind(expires, at: 5)
        _ = try insert.step()
        return id
    }

    func expire() throws {
        let delete = try db.prepare("DELETE FROM sources WHERE expires <= ?")
        try delete.bind(now, at: 1)
        _ = try delete.step()
    }

    func write(
        _ scope: FindingScope,
        _ requestID: String,
        _ action: FindingWrite,
        _ input: String
    ) throws -> FindingPreview {
        try Self.validate(requestID, bytes: 64)
        try Self.validate(input, bytes: 512)
        let request = Data(SHA256.hash(data: Data(requestID.utf8)))
        let text = try Self.redacted(input)
        try Self.validate(text, bytes: 512)
        let retry = try db.prepare(
            """
            SELECT id, revision, source, body, current FROM findings
            WHERE project = ? AND author = ? AND request = ?
            """
        )
        try retry.bind(scope.project, at: 1)
        try retry.bind(scope.author, at: 2)
        try retry.bind(request, at: 3)
        if try retry.step(), let id = retry.string(at: 0) {
            guard retry.int(at: 4) == 1, retry.data(at: 3) == Data(text.utf8) else {
                throw FindingError.conflict
            }
            switch action {
            case .create(let source):
                guard retry.string(at: 2) == source, retry.int(at: 1) == 1 else {
                    throw FindingError.conflict
                }
            case .correct(let target, let expected):
                guard target == id, retry.int(at: 1) - 1 == expected else {
                    throw FindingError.conflict
                }
            }
            return try preview(id)
        }

        let id: String
        let revision: Int
        let source: String
        switch action {
        case .create(let sourceID):
            try Self.validateID(sourceID)
            let match = try db.prepare("SELECT 1 FROM sources WHERE project = ? AND id = ?")
            try match.bind(scope.project, at: 1)
            try match.bind(sourceID, at: 2)
            guard try match.step() else { throw FindingError.unavailable }
            source = sourceID
            id = UUID().uuidString
            revision = 1
        case .correct(let target, let expected):
            try Self.validateID(target)
            let match = try db.prepare(
                """
                SELECT revision, source FROM findings
                WHERE project = ? AND author = ? AND id = ? AND current = 1
                """
            )
            try match.bind(scope.project, at: 1)
            try match.bind(scope.author, at: 2)
            try match.bind(target, at: 3)
            guard try match.step(), let sourceID = match.string(at: 1) else {
                throw FindingError.unavailable
            }
            guard match.int(at: 0) == expected else { throw FindingError.conflict }
            source = sourceID
            id = target
            revision = expected + 1
            let retire = try db.prepare(
                "UPDATE findings SET current = 0 WHERE id = ? AND current = 1"
            )
            try retire.bind(id, at: 1)
            _ = try retire.step()
        }
        let insert = try db.prepare(
            """
            INSERT INTO findings(project, id, revision, source, author, body, created, request, preview)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        )
        try insert.bind(scope.project, at: 1)
        try insert.bind(id, at: 2)
        try insert.bind(revision, at: 3)
        try insert.bind(source, at: 4)
        try insert.bind(scope.author, at: 5)
        try insert.bind(text, at: 6)
        try insert.bind(now, at: 7)
        try insert.bind(request, at: 8)
        try insert.bind(Self.previewText(text), at: 9)
        _ = try insert.step()
        return try preview(id)
    }

    func evidence(_ scope: FindingScope, _ id: String) throws -> FindingEvidence {
        try Self.validateID(id)
        let row = try db.prepare(
            """
            SELECT s.id, s.kind, s.body, f.body FROM findings f JOIN sources s ON f.source = s.id
            WHERE f.project = ? AND f.id = ? AND f.current = 1
            """
        )
        try row.bind(scope.project, at: 1)
        try row.bind(id, at: 2)
        guard try row.step(), let source = row.string(at: 0),
            let kind = FindingSourceKind(rawValue: row.string(at: 1) ?? ""),
            let text = row.string(at: 2), let finding = row.string(at: 3)
        else { throw FindingError.unavailable }
        return FindingEvidence(
            sourceID: source,
            sourceKind: kind,
            text: try Self.sourceText(text),
            finding: finding,
            untrusted: true
        )
    }

    static let projection = "sequence, id, revision, source, author, preview, created"

    private func preview(_ id: String) throws -> FindingPreview {
        let row = try db.prepare(
            "SELECT \(Self.projection) FROM findings WHERE id = ? AND current = 1"
        )
        try row.bind(id, at: 1)
        guard try row.step() else { throw FindingError.unavailable }
        return try decode(row)
    }

    static func sourceText(_ text: String) throws -> String {
        let masked = try redacted(text)
        try validate(masked, bytes: 2048)
        return masked
    }

    private static func redacted(_ text: String) throws -> String {
        let visible = text.unicodeScalars.filter { scalar in
            let value = scalar.value
            return !scalar.properties.isBidiControl && !(0x80...0x9F).contains(value)
                && !(0xE0000...0xE007F).contains(value) && !(0xE0100...0xE01EF).contains(value)
                && !(0x2060...0x2064).contains(value)
                && ![0x00AD, 0x034F, 0x180E, 0x200B, 0x3164, 0xFEFF].contains(value)
        }
        return try stableMask(String(String.UnicodeScalarView(visible)))
    }

    private static func stableMask(_ text: String, preview: Bool = false) throws -> String {
        let redactor = Redactor()
        var current = text
        for _ in 0..<4 {
            let masked = redactor.redact(current)
            if masked.utf8.elementsEqual(current.utf8) { return current }
            current = preview ? prefix(masked) : masked
        }
        throw FindingError.invalid
    }

    static func previewText(_ text: String) throws -> String {
        guard text.utf8.count > 160 else { return text }
        return try stableMask(prefix(text), preview: true)
    }

    private static func prefix(_ text: String) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + character.utf8.count <= 160 else { break }
            result.append(character)
        }
        return result
    }

    func decode(_ row: Statement) throws -> FindingPreview {
        guard let id = row.string(at: 1) else { throw FindingError.unavailable }
        let deleted = row.isNull(at: 3)
        return FindingPreview(
            id: id,
            revision: row.int(at: 2),
            deleted: deleted,
            author: try row.string(at: 4).map(Self.redacted),
            sourceID: row.string(at: 3),
            preview: row.string(at: 5),
            kind: deleted ? nil : "agentInterpretation",
            timestamp: deleted ? nil : row.double(at: 6),
            untrusted: true
        )
    }
}
