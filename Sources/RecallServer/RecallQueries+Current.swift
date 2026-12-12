import Foundation
import RecallCore
import RecallStorage

extension RecallQueries {
    static let currentMinutes = 30
    static let currentByteLimit = 2_048

    public func currentContext(_ parameters: QueryParameters) throws -> String {
        try parameters.requireOnly([])
        return try currentContext(minutes: Self.currentMinutes, until: parameters.now)
    }

    public func currentContext(minutes: Int, until: Date = Date()) throws -> String {
        let since = until.addingTimeInterval(TimeInterval(-60 * minutes))
        return Self.currentContext(
            minutes: minutes,
            visits: try database.moments.windowVisits(from: since, to: until, limit: 50),
            searches: try searches(from: since, to: until, limit: 20),
            timeZone: .current
        )
    }

    static func currentContext(
        minutes: Int,
        visits: [WindowVisit],
        searches: [WebSearchList.Search],
        timeZone: TimeZone
    ) -> String {
        let pages = visits.filter { visit in
            !isUntitled(DayRecap.title(visit.windowTitle, app: visit.app))
                && !isResultsPage(visit, of: searches)
        }.map { visit -> (at: Date, line: String) in
            let title = DayRecap.title(visit.windowTitle, app: visit.app)
            var line = "\(DayRecap.oneLine(visit.app)): \(DayRecap.oneLine(title))"
            if let host = host(of: visit), !host.isEmpty {
                line += " (\(DayRecap.oneLine(host)))"
            }
            return (at: visit.lastSeen, line: line)
        }
        let typed = searches.map { search -> (at: Date, line: String) in
            let line =
                "searched \"\(DayRecap.oneLine(search.query))\" on \(DayRecap.oneLine(search.site))"
            return (at: search.searchedAt, line: line)
        }
        let entries = (pages + typed).sorted { first, second in
            first.at != second.at ? first.at > second.at : first.line < second.line
        }
        guard !entries.isEmpty else {
            return "Nothing was recorded in the last \(minutes) minutes."
        }
        let clock = DayRecap.clockFormatter(timeZone)
        let header =
            "Last \(minutes) minutes, newest first, times in \(timeZone.identifier), "
            + "no screen text:"
        let all = entries.map { "\(clock.string(from: $0.at)) \($0.line)" }
        var shown = all
        while !shown.isEmpty,
            note(header, shown, leftOut: all.count - shown.count).utf8.count > currentByteLimit
        {
            shown.removeLast()
        }
        return note(header, shown, leftOut: all.count - shown.count)
    }

    private static func note(_ header: String, _ lines: [String], leftOut: Int) -> String {
        let more =
            "\(leftOut) older entries left out; get_recent_activity and get_web_searches "
            + "list them."
        return ([header] + lines + (leftOut > 0 ? [more] : [])).joined(separator: "\n")
    }

    private static func host(of visit: WindowVisit) -> String? {
        visit.url.flatMap { URLComponents(string: $0)?.host }
    }

    static func isUntitled(_ title: String) -> Bool {
        let plain = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["", "untitled", "(untitled)"].contains(plain)
    }

    static func isResultsPage(_ visit: WindowVisit, of searches: [WebSearchList.Search]) -> Bool {
        guard let url = visit.url, WebSearch.query(in: url) != nil,
            let host = host(of: visit)
        else {
            return false
        }
        let title = visit.windowTitle.lowercased()
        return searches.contains { $0.site == host && title.contains($0.query.lowercased()) }
    }
}
