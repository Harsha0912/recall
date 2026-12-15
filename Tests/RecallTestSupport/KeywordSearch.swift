import Foundation
import RecallKit
import RecallServer
import RecallStorage

public struct KeywordSearch: SearchProviding {
    private let database: RecallDatabase

    public init(database: RecallDatabase) {
        self.database = database
    }

    public var supportedModes: [SearchMode] { [.keyword] }

    public func reading(_ database: RecallDatabase) -> any SearchProviding {
        KeywordSearch(database: database)
    }

    public func search(_ request: SearchRequest) throws -> SearchReply {
        let wantsScreen = request.kind != .audio && request.speaker == nil
        let wantsAudio =
            request.kind != .screen && request.app == nil && request.titleOrURLContains.isEmpty
        let screen = wantsScreen ? try screenResults(request) : []
        let audio = wantsAudio ? try audioResults(request) : []
        return SearchReply(
            mode: .keyword,
            results: Self.interleave(screen, audio, limit: request.limit)
        )
    }

    private func screenResults(_ request: SearchRequest) throws -> [SearchResult] {
        let hits = try database.moments.search(
            request.query,
            limit: request.limit,
            app: request.app,
            since: request.since,
            until: request.until,
            mentioning: request.titleOrURLContains
        )
        return hits.map { hit in
            SearchResult(
                kind: .screen,
                startedAt: hit.moment.timestamp,
                endedAt: hit.moment.updatedAt,
                snippet: hit.snippet,
                app: hit.moment.appName,
                windowTitle: hit.moment.windowTitle,
                url: hit.moment.url
            )
        }
    }

    private func audioResults(_ request: SearchRequest) throws -> [SearchResult] {
        let hits = try database.transcripts.search(
            request.query,
            limit: request.limit,
            since: request.since,
            until: request.until,
            speaker: request.speaker
        )
        return hits.map { hit in
            SearchResult(
                kind: .audio,
                startedAt: hit.record.startedAt,
                endedAt: hit.record.endedAt,
                snippet: hit.snippet,
                speaker: hit.record.speaker,
                stream: hit.record.stream.rawValue
            )
        }
    }

    static func interleave(_ first: [SearchResult], _ second: [SearchResult], limit: Int)
        -> [SearchResult]
    {
        var merged: [SearchResult] = []
        for index in 0..<max(first.count, second.count) {
            if index < first.count { merged.append(first[index]) }
            if index < second.count { merged.append(second[index]) }
        }
        return Array(merged.prefix(limit))
    }
}
