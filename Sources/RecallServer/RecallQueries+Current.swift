import Foundation
import RecallStorage

extension RecallQueries {
    static let currentMinutes = 30
    static let currentByteLimit = 1_024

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
        let pages = visits.map { visit -> (at: Date, line: String) in
            var line = "\(DayRecap.oneLine(visit.app)): \(DayRecap.oneLine(visit.windowTitle))"
            if let host = visit.url.flatMap({ URLComponents(string: $0)?.host }), !host.isEmpty {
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
        var lines = [header] + entries.map { "\(clock.string(from: $0.at)) \($0.line)" }
        var bytes = lines.reduce(lines.count - 1) { $0 + $1.utf8.count }
        while bytes > currentByteLimit, lines.count > 1 {
            bytes -= lines.removeLast().utf8.count + 1
        }
        return lines.joined(separator: "\n")
    }
}
