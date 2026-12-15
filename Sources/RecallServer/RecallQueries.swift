import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import os

package struct ClaudeSharing: Sendable {
    private let lastFilter = OSAllocatedUnfairLock(initialState: Optional<ShareFilter>.none)

    package init() {}

    func current(in directory: URL) throws -> ShareFilter? {
        try lastFilter.withLock { previous in
            if let current = try ConfigFile.claudeFilter(in: directory) {
                previous = current
            }
            return previous
        }
    }
}

public struct RecallQueries: Sendable {
    var database: RecallDatabase
    var searcher: any SearchProviding
    let recordingControl: RecordingControl
    let dataDirectory: URL
    let mediaFiles: LazyMediaFiles?
    private let sharing = ClaudeSharing()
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

    package func refreshingClaudeFilter(using session: ClaudeSharing? = nil) throws -> RecallQueries
    {
        do {
            let filter = try (session ?? sharing).current(in: dataDirectory)
            return filter.map(hiding) ?? self
        } catch {
            throw APIError(
                status: 500,
                code: "config",
                message: "Cannot read the sharing settings."
            )
        }
    }

    func hiding(_ filter: ShareFilter) -> RecallQueries {
        var shared = self
        shared.database = database.hiding(filter)
        shared.searcher = searcher.reading(shared.database)
        return shared
    }

    public func search(
        _ parameters: QueryParameters,
        answerLines: Bool = false
    ) async throws -> SearchReply {
        try await search(parameters, answerLines: answerLines, phrase: false)
    }

    func search(_ parameters: QueryParameters, answerLines: Bool, phrase: Bool) async throws
        -> SearchReply
    {
        try parameters.requireOnly(
            ["q", "mode", "kind", "app", "speaker", "since", "until", "limit", "cwd"]
        )
        guard let query = try parameters.string("q", maxLength: 500) else {
            throw APIError.badRequest("q is required: the words to look for.")
        }
        let selected: SearchMode? = try parameters.choice("mode")
        if phrase && (!(searcher is ServiceSearch) || (selected != nil && selected != .keyword)) {
            throw APIError.badRequest("Phrase search requires keyword search.")
        }
        let mode = selected ?? (phrase ? .keyword : searcher.supportedModes[0])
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
        request.phrase = phrase
        request.answerLines = answerLines && !phrase
        return try await searcher.search(request)
    }

    public func timeline(_ parameters: QueryParameters) throws -> TimelinePage {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let limit = try parameters.limit(default: 30, max: 1_000)
        var fetch = limit + 1
        while true {
            let moments = try database.moments.moments(
                from: range.since,
                to: range.until,
                limit: fetch,
                newestFirst: true
            )
            let transcripts = try database.transcripts.segments(
                from: range.since,
                to: range.until,
                limit: fetch,
                newestFirst: true,
                withTextOnly: true
            )
            let entries =
                moments.map(RecordEntry.init(moment:))
                + transcripts.map(RecordEntry.init(transcript:))
            let newestFirst = entries.sorted { $0.startedAt > $1.startedAt }
            let page = TimelinePage(newestFirst: newestFirst, limit: limit, since: range.since)
            let screens = page.entries.filter { $0.kind == .screen }.count
            let screensCut = moments.count == fetch && screens == fetch
            let speechCut = transcripts.count == fetch && page.entries.count - screens == fetch
            if !screensCut, !speechCut {
                return page
            }
            fetch *= 2
        }
    }

    public func transcript(_ parameters: QueryParameters) throws -> RecordPage {
        try parameters.requireOnly(["since", "until", "speaker", "limit", "conversations"])
        let range = try speechRange(parameters)
        let speaker = try parameters.string("speaker")
        let limit = try parameters.limit(default: 500, max: 2_000)
        var fetch = limit + 1
        while true {
            let segments = try database.transcripts.segments(
                startedFrom: range.since,
                to: range.until,
                speaker: speaker,
                limit: fetch,
                withTextOnly: true
            )
            let page = RecordPage(
                sorted: segments.map(RecordEntry.init(transcript:)),
                limit: limit,
                budgetNote: Self.transcriptPageNote
            )
            if segments.count < fetch || page.entries.count < fetch {
                return page
            }
            fetch *= 2
        }
    }

    private func speechRange(_ parameters: QueryParameters) throws -> (since: Date, until: Date) {
        guard let count = try parameters.wholeNumber("conversations") else {
            return try parameters.timeRange(defaultSpan: Self.defaultSpan)
        }
        guard try parameters.string("since") == nil else {
            throw APIError.badRequest("Use since or conversations, not both.")
        }
        let until = try parameters.time("until") ?? parameters.now
        let since = try database.transcripts.speechGroupStart(count, before: until) ?? until
        return (since, until)
    }

    static let transcriptPageNote =
        "Page ended near 6 KB, before limit. Next: since=nextSince, same until and speaker."

    public func digest(_ parameters: QueryParameters) throws -> DigestResponse {
        try parameters.requireOnly(["date"])
        guard let asked = try parameters.string("date") else {
            throw APIError.badRequest("date is required, like 2026-11-28.")
        }
        let date = Self.day(named: asked, now: parameters.now)
        guard date.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else {
            throw APIError.badRequest("date must look like 2026-11-28, today or yesterday.")
        }
        guard let start = SinceParser.date(from: date, now: parameters.now),
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start)
        else {
            throw APIError.badRequest("date must be a real day, like 2026-11-28.")
        }
        let visits = try database.moments.windowVisits(from: start, to: end, limit: 500).map {
            var visit = $0
            visit.firstSeen = max(visit.firstSeen, start)
            visit.lastSeen = min(visit.lastSeen, end.addingTimeInterval(-1))
            return visit
        }
        let speech = try database.transcripts.segments(from: start, to: end, withTextOnly: true).map
        {
            var segment = $0
            segment.startedAt = max(segment.startedAt, start)
            segment.endedAt = max(
                segment.startedAt,
                min(segment.endedAt, end.addingTimeInterval(-1))
            )
            return segment
        }
        let recap = DayRecap.markdown(
            day: date,
            visits: visits,
            moments: try database.moments.moments(from: start, to: end),
            away: try database.moments.awayStretches(from: start, to: end),
            speech: speech,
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
