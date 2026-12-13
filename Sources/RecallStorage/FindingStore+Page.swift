import CryptoKit
import Foundation

extension FindingStore {
    struct Position {
        var after: Int
        let through: Int

        var bytes: Data {
            let values = [Int64(after).bigEndian, Int64(through).bigEndian]
            return values.withUnsafeBytes { Data($0) }
        }

        static func open(_ cursor: String, _ key: SymmetricKey, _ context: Data) throws -> Position
        {
            guard cursor.utf8.count <= 256, let data = Data(base64Encoded: cursor),
                let box = try? AES.GCM.SealedBox(combined: data),
                let plain = try? AES.GCM.open(box, using: key, authenticating: context),
                let saved = Position.decode(plain)
            else { throw FindingError.invalid }
            return saved
        }

        func seal(_ key: SymmetricKey, _ context: Data) throws -> String {
            let box = try AES.GCM.seal(bytes, using: key, authenticating: context)
            guard let sealed = box.combined else { throw FindingError.unavailable }
            return sealed.base64EncodedString()
        }

        private static func decode(_ data: Data) -> Position? {
            let width = MemoryLayout<Int64>.size
            guard data.count == 2 * width else { return nil }
            return data.withUnsafeBytes { bytes in
                Position(
                    after: Int(Int64(bigEndian: bytes.loadUnaligned(as: Int64.self))),
                    through: Int(
                        Int64(bigEndian: bytes.loadUnaligned(fromByteOffset: width, as: Int64.self))
                    )
                )
            }
        }
    }

    func page(
        _ scope: FindingScope,
        _ key: SymmetricKey,
        _ query: String?,
        _ cursor: String?,
        _ limit: Int
    ) throws -> FindingPage {
        guard (1...10).contains(limit) else { throw FindingError.invalid }
        let fullText = query != nil && scope.permissions.contains(.evidence)
        let column = fullText ? "body" : "preview"
        let cursorScope = query == nil ? column : "\(column)-descending"
        let context = try JSONEncoder().encode([scope.project, scope.author, query, cursorScope])
        var position: Position
        if let cursor {
            position = try Position.open(cursor, key, context)
        } else if query != nil {
            let last = try db.prepare(
                "SELECT max(sequence) FROM findings WHERE project = ? AND current = 1"
            )
            try last.bind(scope.project, at: 1)
            _ = try last.step()
            position = Position(after: 0, through: last.int(at: 0))
        } else {
            position = Position(after: 0, through: Int.max)
        }

        let rows: Statement
        if let query {
            let distinct = fullText ? Self.excludeNewerClaims : ""
            rows = try db.prepare(
                """
                SELECT \(Self.projection) FROM findings f
                WHERE project = ?1 AND current = 1 AND sequence <= min(?2, ?3)
                    AND instr(lower(\(column)), lower(?4)) > 0
                    \(distinct)
                ORDER BY sequence DESC LIMIT ?5
                """
            )
            try rows.bind(position.after == 0 ? Int.max : position.after - 1, at: 2)
            try rows.bind(position.through, at: 3)
            try rows.bind(query, at: 4)
            try rows.bind(limit + 1, at: 5)
        } else {
            rows = try db.prepare(
                """
                SELECT \(Self.projection) FROM findings
                WHERE project = ? AND current = 1 AND sequence > ? AND sequence <= ?
                ORDER BY sequence LIMIT ?
                """
            )
            try rows.bind(position.after, at: 2)
            try rows.bind(position.through, at: 3)
            try rows.bind(limit + 1, at: 4)
        }
        try rows.bind(scope.project, at: 1)
        var items: [FindingPreview] = []
        var more = false
        while try rows.step() {
            if items.count == limit {
                more = true
                break
            }
            items.append(try decode(rows))
            position.after = rows.int(at: 0)
        }
        var next: String?
        if more || query == nil {
            next = try position.seal(key, context)
        }
        return FindingPage(items: items, cursor: next, hasMore: more)
    }

    private static let excludeNewerClaims = """
        AND NOT EXISTS (
            SELECT 1 FROM findings newer JOIN sources s ON s.id = newer.source
            WHERE newer.project = f.project AND newer.current = 1
                AND newer.author = f.author AND newer.body = f.body
                AND newer.sequence > f.sequence AND newer.sequence <= ?3
                AND s.kind = (SELECT kind FROM sources WHERE id = f.source)
        )
        """
}
