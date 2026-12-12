import Foundation
import RecallCore
import RecallStorage

public struct TodaySummary: Equatable, Sendable {
    public var apps: Int
    public var searches: Int

    public init(apps: Int, searches: Int) {
        self.apps = apps
        self.searches = searches
    }

    public static func read(from moments: MomentStore, now: Date = Date()) throws -> TodaySummary {
        let start = Calendar.current.startOfDay(for: now)
        let pages = try moments.pageAddresses(from: start, to: now, limit: 5_000)
        let redactor = Redactor()
        let queries = Set(
            pages.compactMap { WebSearch.query(in: $0.url).map(redactor.redact)?.lowercased() }
        )
        return TodaySummary(
            apps: try moments.appCount(from: start, to: now),
            searches: queries.count
        )
    }

    public var line: String {
        let apps = apps == 1 ? "1 app" : "\(apps) apps"
        let searches = searches == 1 ? "1 web search" : "\(searches) web searches"
        return "Today: \(apps), \(searches)"
    }
}
