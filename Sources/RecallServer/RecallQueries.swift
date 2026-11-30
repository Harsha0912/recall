import Foundation
import RecallCore
import RecallKit
import RecallStorage

/// What the REST API and the MCP tools can ask. Both call these same
/// methods, so they check inputs and answer in exactly the same way.
///
/// Everything here only reads, except `control`, which flips the pause and
/// call mode switches through `RecordingControl`.
public struct RecallQueries: Sendable {
    let database: RecallDatabase
    let searcher: any SearchProviding
    let recordingControl: RecordingControl
    let dataDirectory: URL
    /// The encrypted video files, for `GET /v1/frame`. Opened only when a
    /// frame is asked for, so a server that never shows one never reads
    /// the media key.
    let mediaFiles: LazyMediaFiles?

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

    /// Without `since`, the timeline and transcript show the last hour.
    static let defaultSpan: TimeInterval = 3_600

    public func search(_ parameters: QueryParameters) async throws -> SearchResponse {
        try parameters.requireOnly(
            ["q", "mode", "kind", "app", "speaker", "since", "until", "limit"]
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
        let request = SearchRequest(
            query: query,
            mode: mode,
            kind: try parameters.choice("kind") ?? .all,
            app: try parameters.string("app"),
            speaker: try parameters.string("speaker"),
            since: since,
            until: until,
            limit: try parameters.limit(default: 20, max: 100)
        )
        return try await searcher.search(request)
    }

    /// Screen text and transcripts merged in time order.
    public func timeline(_ parameters: QueryParameters) throws -> RecordPage {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let limit = try parameters.limit(default: 200, max: 1_000)
        // One more than the limit from each table is enough to fill the
        // page and know whether more follow, whatever the merged order.
        let moments = try database.moments.moments(
            from: range.since,
            to: range.until,
            limit: limit + 1
        )
        let transcripts = try database.transcripts.segments(
            from: range.since,
            to: range.until,
            limit: limit + 1
        )
        let entries =
            moments.map(RecordEntry.init(moment:))
            + transcripts.map(RecordEntry.init(transcript:))
        return RecordPage(sorted: entries.sorted { $0.startedAt < $1.startedAt }, limit: limit)
    }

    /// Transcript segments in time order, optionally for one speaker.
    public func transcript(_ parameters: QueryParameters) throws -> RecordPage {
        try parameters.requireOnly(["since", "until", "speaker", "limit"])
        let range = try parameters.timeRange(defaultSpan: Self.defaultSpan)
        let speaker = try parameters.string("speaker")
        let limit = try parameters.limit(default: 500, max: 2_000)
        let segments = try database.transcripts.segments(
            from: range.since,
            to: range.until,
            speaker: speaker,
            limit: limit + 1
        )
        return RecordPage(sorted: segments.map(RecordEntry.init(transcript:)), limit: limit)
    }

    /// The day's digest, read from `<data folder>/digests/<date>.md`.
    /// Writing digests comes in a later milestone; this only reads them.
    public func digest(_ parameters: QueryParameters) throws -> DigestResponse {
        try parameters.requireOnly(["date"])
        guard let date = try parameters.string("date") else {
            throw APIError.badRequest("date is required, like 2026-11-28.")
        }
        // Checking the exact shape also stops a path like ../../secret.
        guard date.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else {
            throw APIError.badRequest("date must look like 2026-11-28.")
        }
        let file = dataDirectory.appendingPathComponent("digests/\(date).md")
        guard let markdown = try? String(contentsOf: file, encoding: .utf8) else {
            throw APIError.notFound(
                "No digest for \(date). Recall does not write digests yet; "
                    + "a later version adds them."
            )
        }
        return DigestResponse(date: date, markdown: markdown)
    }

    /// Pauses or resumes recording, or turns call mode on or off. Returns
    /// the switches after the change.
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
