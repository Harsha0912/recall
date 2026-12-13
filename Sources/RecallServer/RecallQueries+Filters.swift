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
        var firstIndex: [String: Int] = [:]
        var searches: [WebSearchList.Search] = []
        for page in pages {
            guard let query = WebSearch.query(in: page.url).map(redactor.redact) else { continue }
            let site = URLComponents(string: page.url)?.host ?? ""
            let search = WebSearchList.Search(query: query, site: site, searchedAt: page.seenAt)
            if repeats {
                searches.append(search)
            } else if let index = firstIndex[query.lowercased()] {
                searches[index] = search
            } else {
                firstIndex[query.lowercased()] = searches.count
                searches.append(search)
            }
        }
        searches.sort { first, second in
            first.searchedAt != second.searchedAt
                ? first.searchedAt > second.searchedAt : first.query < second.query
        }
        return Array(searches.prefix(limit))
    }

    public func recentActivity(_ parameters: QueryParameters) throws -> ActivityList {
        try parameters.requireOnly(["since", "until", "limit", "cwd"])
        let range = try parameters.timeRange(defaultSpan: 7_200)
        let limit = try parameters.limit(default: 20, max: 100)
        let folder = try parameters.string("cwd", maxLength: 1_000)
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        let windows = try database.moments.windowVisits(
            from: range.since,
            to: range.until,
            limit: limit,
            mentioning: folder.flatMap { ["/", ".", ".."].contains($0) ? nil : $0 }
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
