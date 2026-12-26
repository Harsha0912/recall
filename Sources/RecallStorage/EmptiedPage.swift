import Foundation
import RecallCore

enum EmptiedPage {
    static func sql(_ table: String) -> String {
        """
        (\(table).window_title = '' AND \(table).url IS NULL AND \(table).text = ''
            AND NOT EXISTS (SELECT 1 FROM moment_blocks WHERE moment_rowid = \(table).rowid))
        """
    }

    static func hasPicturesSQL(from start: String, before end: String) -> String {
        """
        (EXISTS (SELECT 1 FROM frames WHERE captured_at >= \(start) AND captured_at < \(end))
            OR EXISTS (SELECT 1 FROM video_segments AS v
                WHERE v.started_at < \(end) AND v.ended_at >= \(start)
                    AND v.bytes > 0 AND NOT EXISTS (
                    SELECT 1 FROM frames WHERE frames.video_segment_id = v.id)))
        """
    }

    static func mayGoSQL(lead: String) -> String {
        let next = """
            coalesce((SELECT min(later.timestamp) FROM moments AS later
                WHERE later.timestamp > moments.timestamp
                  AND \(MomentStore.originalSQL("later."))), 9e999)
            """
        let pictures = hasPicturesSQL(from: "moments.timestamp - \(lead)", before: next)
        return "NOT (\(sql("moments")) AND \(pictures))"
    }

    static func pictureIsClearSQL() -> String {
        let at = "frames.captured_at"
        let original = MomentStore.originalSQL("e.")
        return """
            NOT EXISTS (SELECT 1 FROM moments AS e
                WHERE e.rowid = frames.moment_rowid AND \(sql("e")))
            AND NOT coalesce((SELECT \(sql("e")) FROM moments AS e
                WHERE e.timestamp <= \(at) AND \(original) ORDER BY e.timestamp DESC LIMIT 1), 0)
            AND NOT coalesce((SELECT \(sql("e")) FROM moments AS e
                WHERE e.timestamp > \(at) AND e.timestamp <= \(at) + \(MomentStore.onScreenLimit)
                    AND \(original)
                ORDER BY e.timestamp LIMIT 1), 0)
            """
    }
}

extension Moment {
    package var isEmptied: Bool { windowTitle.isEmpty && url == nil && text.isEmpty }
}

extension MomentStore {
    func shownSQL(_ table: String) throws -> String {
        let shown = try HiddenFunction.shownSQL(hidden, table: table)
        guard leavesOutEmptied else { return shown }
        let name = table.isEmpty ? "moments" : String(table.dropLast())
        return "\(shown) AND NOT \(EmptiedPage.sql(name))"
    }

    package func contains(id: UUID) throws -> Bool {
        try database.locked {
            let statement = try database.prepare(
                "SELECT 1 FROM moments AS m WHERE m.id = ?1 AND NOT \(EmptiedPage.sql("m"))"
            )
            try statement.bind(id.uuidString, at: 1)
            return try statement.step()
        }
    }

    func remove(_ page: SavedPage, before start: Date, keepingEntry: Bool) throws {
        guard keepingEntry, page.timestamp < start, let id = UUID(uuidString: page.id),
            var end = try storedRow(id: id).map(\.moment.updatedAt)
        else { return try delete(page) }
        if let updated = end, updated >= start {
            end = try lastPicture(of: page, before: start)
        }
        try empty(id, endingAt: end)
    }

    func empty(_ id: UUID, endingAt end: Date?) throws {
        guard let row = try storedRow(id: id) else { return }
        var moment = row.moment
        moment.windowTitle = ""
        moment.url = nil
        moment.text = ""
        moment.updatedAt = end
        try update(moment)
        try forgetVectors(rowID: row.rowID)
        try database.execute("UPDATE embedding_queue SET generation = generation + 1")
    }

    private func lastPicture(of page: SavedPage, before start: Date) throws -> Date? {
        let statement = try database.prepare(
            "SELECT max(captured_at) FROM frames WHERE moment_rowid = ?1 AND captured_at < ?2"
        )
        try statement.bind(page.rowID, at: 1)
        try statement.bind(start, at: 2)
        guard try statement.step(), !statement.isNull(at: 0) else { return nil }
        return max(statement.date(at: 0), page.timestamp)
    }
}

extension VideoStore {
    func hasPictures(from start: Date, before end: Date) throws -> Bool {
        let statement = try database.prepare(
            "SELECT 1 WHERE \(EmptiedPage.hasPicturesSQL(from: "?1", before: "?2"))"
        )
        try TimeRange.bind(start.addingTimeInterval(-MomentStore.onScreenLimit), end, to: statement)
        return try statement.step()
    }
}
