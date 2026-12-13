import CryptoKit
import Foundation

public struct FindingSourcePreview: Codable, Equatable, Sendable {
    public let sourceID: String
    public let deleted: Bool
    public let sourceKind: FindingSourceKind?
    public let preview: String?
    public let untrusted: Bool
}

public struct FindingSourcePage: Codable, Sendable {
    public let items: [FindingSourcePreview]
    public let cursor: String
    public let hasMore: Bool
}

public struct FindingSourceEvidence: Codable, Sendable {
    public let sourceID: String
    public let sourceKind: FindingSourceKind
    public let text: String
    public let untrusted: Bool
}

extension FindingStore {
    static let sourceSchema = """
        CREATE TABLE IF NOT EXISTS source_feed(
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            project TEXT NOT NULL, id TEXT NOT NULL UNIQUE
        );
        CREATE INDEX IF NOT EXISTS source_changes ON source_feed(project, sequence);
        INSERT INTO source_feed(project, id)
            SELECT project, id FROM sources WHERE NOT EXISTS (SELECT 1 FROM source_feed)
            ORDER BY rowid;
        CREATE TRIGGER IF NOT EXISTS register_source AFTER INSERT ON sources
        BEGIN
            INSERT INTO source_feed(project, id) VALUES (NEW.project, NEW.id);
        END;
        CREATE TRIGGER IF NOT EXISTS retire_source AFTER DELETE ON sources
        BEGIN
            DELETE FROM source_feed WHERE id = OLD.id;
            INSERT INTO source_feed(project, id) VALUES (OLD.project, OLD.id);
        END;
        """

    static let manifestSchema = """
        CREATE TABLE IF NOT EXISTS manifest_links(
            manifest TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
            observation TEXT NOT NULL,
            PRIMARY KEY(manifest, observation)
        );
        CREATE INDEX IF NOT EXISTS by_observation ON manifest_links(observation);
        """

    func registerManifest(project: String, text: String, ids: [String]) throws -> String {
        guard (1...64).contains(ids.count) else { throw FindingError.invalid }
        for id in ids { try Self.validateID(id) }
        guard Set(ids).count == ids.count else { throw FindingError.invalid }
        let manifest = try register(
            project: project,
            text: text,
            expires: .distantFuture,
            kind: .observation
        )
        for id in ids {
            let link = try db.prepare(
                """
                INSERT INTO manifest_links(manifest, observation)
                SELECT ?, id FROM sources
                WHERE id = ? AND project = ? AND kind = ? AND expires > ?
                AND NOT EXISTS (SELECT 1 FROM manifest_links WHERE manifest = sources.id)
                """
            )
            try link.bind(manifest, at: 1)
            try link.bind(id, at: 2)
            try link.bind(project, at: 3)
            try link.bind(FindingSourceKind.observation.rawValue, at: 4)
            try link.bind(now, at: 5)
            _ = try link.step()
            guard db.changes == 1 else { throw FindingError.unavailable }
        }
        return manifest
    }

    func withdrawManifests(for id: String, replacing: Bool) throws {
        try Self.validateID(id)
        if replacing {
            let row = try db.prepare("SELECT 1 FROM manifest_links WHERE manifest = ?")
            try row.bind(id, at: 1)
            guard try !row.step() else { throw FindingError.unavailable }
        }
        let withdraw = try db.prepare(
            "DELETE FROM sources WHERE id IN (SELECT manifest FROM manifest_links WHERE observation = ?)"
        )
        try withdraw.bind(id, at: 1)
        _ = try withdraw.step()
    }

    func remove(_ id: String) throws {
        try Self.validateID(id)
        let delete = try db.prepare("DELETE FROM sources WHERE id = ?")
        try delete.bind(id, at: 1)
        _ = try delete.step()
    }

    func replace(_ id: String, text: String, expires: Date) throws -> String {
        try Self.validateID(id)
        try Self.validate(text, bytes: 2048)
        let row = try db.prepare("SELECT project, kind FROM sources WHERE id = ?")
        try row.bind(id, at: 1)
        guard try row.step(), let project = row.string(at: 0),
            let kind = FindingSourceKind(rawValue: row.string(at: 1) ?? "")
        else { throw FindingError.unavailable }
        try remove(id)
        return try register(project: project, text: text, expires: expires, kind: kind)
    }

    func sourcePage(
        _ scope: FindingScope,
        _ key: SymmetricKey,
        _ cursor: String?,
        _ limit: Int
    ) throws -> FindingSourcePage {
        guard (1...10).contains(limit) else { throw FindingError.invalid }
        let context = try JSONEncoder().encode([scope.project, scope.author, "source_changes"])
        var position =
            try cursor.map { try Position.open($0, key, context) }
            ?? Position(after: 0, through: Int.max)
        let rows = try db.prepare(
            """
            SELECT f.sequence, f.id, s.kind, s.body FROM source_feed f
            LEFT JOIN sources s ON s.id = f.id AND s.project = f.project
            WHERE f.project = ? AND f.sequence > ? ORDER BY f.sequence LIMIT ?
            """
        )
        try rows.bind(scope.project, at: 1)
        try rows.bind(position.after, at: 2)
        try rows.bind(limit + 1, at: 3)
        var items: [FindingSourcePreview] = []
        var more = false
        while try rows.step() {
            if items.count == limit {
                more = true
                break
            }
            guard let id = rows.string(at: 1) else { throw FindingError.unavailable }
            let text = rows.string(at: 3)
            let preview = text.flatMap { try? Self.previewText(Self.sourceText($0)) }
            items.append(
                FindingSourcePreview(
                    sourceID: id,
                    deleted: rows.isNull(at: 3),
                    sourceKind: rows.string(at: 2).flatMap(FindingSourceKind.init(rawValue:)),
                    preview: preview,
                    untrusted: true
                )
            )
            position.after = rows.int(at: 0)
        }
        return FindingSourcePage(
            items: items,
            cursor: try position.seal(key, context),
            hasMore: more
        )
    }

    func sourceEvidence(_ scope: FindingScope, _ id: String) throws -> FindingSourceEvidence {
        try Self.validateID(id)
        let row = try db.prepare("SELECT kind, body FROM sources WHERE project = ? AND id = ?")
        try row.bind(scope.project, at: 1)
        try row.bind(id, at: 2)
        guard try row.step(), let kind = FindingSourceKind(rawValue: row.string(at: 0) ?? ""),
            let text = row.string(at: 1)
        else { throw FindingError.unavailable }
        return FindingSourceEvidence(
            sourceID: id,
            sourceKind: kind,
            text: try Self.sourceText(text),
            untrusted: true
        )
    }
}
