import Foundation
import RecallCore
import RecallStorage

extension RecallQueries {
    public func apps(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.moments.appNames(limit: limit))
    }

    public func speakers(_ parameters: QueryParameters) throws -> NameList {
        try parameters.requireOnly(["limit"])
        let limit = try parameters.limit(default: 100, max: 500)
        return NameList(names: try database.transcripts.speakerNames(limit: limit))
    }

    public func webSearches(_ parameters: QueryParameters) throws -> WebSearchList {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: 86_400)
        let limit = try parameters.limit(default: 20, max: 100)
        let found = try searches(from: range.since, to: range.until, limit: limit)
        return WebSearchList(searches: found)
    }

    func searches(
        from start: Date,
        to end: Date,
        limit: Int,
        repeats: Bool = false
    ) throws -> [WebSearchList.Search] {
        let pages = try database.moments.pageAddresses(from: start, to: end, limit: 5_000)
        let redactor = Redactor()
        var seen: Set<String> = []
        var searches: [WebSearchList.Search] = []
        for page in pages where searches.count < limit {
            guard let query = WebSearch.query(in: page.url).map(redactor.redact),
                repeats || seen.insert(query.lowercased()).inserted
            else { continue }
            let site = URLComponents(string: page.url)?.host ?? ""
            searches.append(WebSearchList.Search(query: query, site: site, searchedAt: page.seenAt))
        }
        return searches
    }

    public func recentActivity(_ parameters: QueryParameters) throws -> ActivityList {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: 7_200)
        let limit = try parameters.limit(default: 20, max: 100)
        let windows = try database.moments.windowVisits(
            from: range.since,
            to: range.until,
            limit: limit
        )
        return ActivityList(windows: windows)
    }

    public func searchModes(_ parameters: QueryParameters) throws -> SearchModes {
        try parameters.requireOnly([])
        return SearchModes(modes: searcher.supportedModes, meaningNote: searcher.meaningNote)
    }
}

public struct NameList: Codable, Equatable, Sendable {
    public var names: [String]
}

public struct WebSearchList: Codable, Equatable, Sendable {
    public var searches: [Search]

    public struct Search: Codable, Equatable, Sendable {
        public var query: String
        public var site: String
        public var searchedAt: Date
    }
}

public struct ActivityList: Codable, Equatable, Sendable {
    public var windows: [WindowVisit]
}

public struct SearchModes: Codable, Equatable, Sendable {
    public var modes: [SearchMode]
    public var meaningNote: String?
}
