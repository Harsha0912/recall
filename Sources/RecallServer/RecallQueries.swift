import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

public struct RecallQueries: Sendable {
    let database: RecallDatabase
    let searcher: any SearchProviding
    let recordingControl: RecordingControl
    let dataDirectory: URL
    let mediaFiles: LazyMediaFiles?
    let frameCache = DecryptedSegmentCache()

    public init(
        database: RecallDatabase,
        searcher: any SearchProviding,
        control: RecordingControl,
        dataDirectory: URL,
        mediaFiles: LazyMediaFiles? = nil
    ) {
        self.database = database
        self.searcher = searcher
        self.recordingControl = control
        self.dataDirectory = dataDirectory
        self.mediaFiles = mediaFiles
    }

    static let defaultSpan: TimeInterval = 3_600

    public func search(
        _ parameters: QueryParameters,
        answerLines: Bool = false
    ) async throws -> SearchReply {
        try parameters.requireOnly(
            ["q", "mode", "kind", "app", "speaker", "since", "until", "limit", "cwd"]
        )
        guard let query = try parameters.string("q", maxLength: 500) else {
            throw APIError.badRequest("q is required: the words to look for.")
        }
        let mode: SearchMode = try parameters.choice("mode") ?? searcher.supportedModes[0]
        guard searcher.supportedModes.contains(mode) else {
            let modes = searcher.supportedModes.map(\.rawValue).joined(separator: ", ")
            throw APIError.badRequest("mode=\(mode.rawValue) is not available now. Use \(modes).")
        }
        let since = try parameters.time("since")
        let until = try parameters.time("until")
        if let since, let until, since >= until {
            throw APIError.badRequest("since must be before until.")
        }
        var request = SearchRequest(
            query: query,
            mode: mode,
            kind: try parameters.choice("kind") ?? .all,
            app: try parameters.string("app"),
            speaker: try parameters.string("speaker"),
            since: since,
            until: until,
            limit: try parameters.limit(default: 20, max: 100),
            titleOrURLContains: try parameters.projectNames("cwd")
        )
        request.answerLines = answerLines
        return try await searcher.search(request)
    }

    public func timeline(_ parameters: QueryParameters) throws -> TimelinePage {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let limit = try parameters.limit(default: 30, max: 1_000)
        let moments = try database.moments.moments(
            from: range.since,
            to: range.until,
            limit: limit + 1,
            newestFirst: true
        )
        let transcripts = try database.transcripts.segments(
            from: range.since,
            to: range.until,
            limit: limit + 1,
            newestFirst: true,
            withTextOnly: true
        )
        let entries =
            moments.map(RecordEntry.init(moment:))
            + transcripts.map(RecordEntry.init(transcript:))
        let newestFirst = entries.sorted { $0.startedAt > $1.startedAt }
        return TimelinePage(newestFirst: newestFirst, limit: limit, since: range.since)
    }

    public func transcript(_ parameters: QueryParameters) throws -> RecordPage {
        try parameters.requireOnly(["since", "until", "speaker", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let speaker = try parameters.string("speaker")
        let limit = try parameters.limit(default: 500, max: 2_000)
        let segments = try database.transcripts.segments(
            from: range.since,
            to: range.until,
            speaker: speaker,
            limit: limit + 1,
            withTextOnly: true
        )
        return RecordPage(sorted: segments.map(RecordEntry.init(transcript:)), limit: limit)
    }

    static let digestLimit = 16_000

    public func digest(_ parameters: QueryParameters) throws -> DigestResponse {
        try parameters.requireOnly(["date"])
        guard let asked = try parameters.string("date") else {
            throw APIError.badRequest("date is required, like 2026-11-28.")
        }
        let date = Self.day(named: asked, now: parameters.now)
        guard date.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else {
            throw APIError.badRequest("date must look like 2026-11-28, today or yesterday.")
        }
        let digests = DigestFolder(dataDirectory: dataDirectory, files: mediaFiles)
        do {
            if let markdown = try digests.read(day: date, limit: Self.digestLimit) {
                return DigestResponse(date: date, markdown: markdown)
            }
        } catch {
            throw APIError(
                status: 500,
                code: "digest_unreadable",
                message: "The digest for \(date) could not be decrypted: \(error)"
            )
        }
        guard let start = SinceParser.date(from: date, now: parameters.now),
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start)
        else {
            throw APIError.badRequest("date must be a real day, like 2026-11-28.")
        }
        let recap = DayRecap.markdown(
            day: date,
            visits: try database.moments.windowVisits(from: start, to: end, limit: 500),
            moments: try database.moments.moments(from: start, to: end, withText: false),
            away: try database.moments.awayStretches(from: start, to: end),
            searches: try searches(from: start, to: end, limit: 15),
            timeZone: .current
        )
        return DigestResponse(date: date, markdown: recap)
    }

    static func day(named text: String, now: Date) -> String {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard ["today", "yesterday"].contains(word),
            let start = SinceParser.date(from: word, now: now)
        else { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: start)
    }

    public func control(body: Data) throws -> RecordingState {
        let change = try ControlChange.decode(body)
        do {
            return try recordingControl.update { state in
                if let paused = change.paused { state.paused = paused }
                if let callMode = change.callMode { state.callMode = callMode }
            }
        } catch {
            throw APIError(status: 500, code: "control_failed", message: "\(error)")
        }
    }
}
