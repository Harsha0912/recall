import Foundation
import RecallCore
import RecallKit
import RecallStorage

struct RecentReplayWindow: Equatable, Sendable {
    static let pageSize = 500

    let start: Date
    let end: Date

    init(start: Date, end: Date) {
        self.start = start
        self.end = max(start, end)
    }

    var duration: TimeInterval { end.timeIntervalSince(start) }

    @concurrent
    static func items(
        in window: RecentReplayWindow,
        context: CaptureContext,
        withoutAudio: Bool = false
    ) async throws -> [SearchItem] {
        try Task.checkCancellation()
        guard window.duration > 0 else { return [] }
        let database = context.database
        var found: [SearchItem] = []
        for part in ReplayPart.allCases {
            var cursor: ReplayCursor?
            repeat {
                try Task.checkCancellation()
                let page = try database.moments.replayPage(
                    part,
                    from: window.start,
                    to: window.end,
                    after: cursor,
                    limit: pageSize
                )
                found += page.rows.map { item(.screen($0)) }
                cursor = page.next
            } while cursor != nil
        }
        for part in ReplayPart.allCases {
            var cursor: ReplayCursor?
            repeat {
                try Task.checkCancellation()
                let page = try database.transcripts.replayPage(
                    part,
                    from: window.start,
                    to: window.end,
                    after: cursor,
                    limit: pageSize,
                    withoutAudio: withoutAudio
                )
                found += page.rows.map { item(.audio($0)) }
                cursor = page.next
            } while cursor != nil
        }
        return found.enumerated()
            .compactMap { entry in
                TimelinePeriod(entry.element)?.clipped(to: window).map { (entry.offset, $0) }
            }
            .sorted { a, b in
                if a.1.item.time != b.1.item.time { return a.1.item.time < b.1.item.time }
                if a.1.source.track != b.1.source.track {
                    return a.1.source.track.rawValue < b.1.source.track.rawValue
                }
                return a.0 < b.0
            }
            .map(\.1.item)
    }

    private static func item(_ source: SearchItem.Source) -> SearchItem {
        SearchItem(source: source, snippet: "", score: 0, foundBy: [])
    }
}
