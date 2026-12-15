import Foundation
import RecallCore
import RecallKit
import RecallStorage

extension RecallQueries {
    static let errorLimit = 5
    static let searchWindow: TimeInterval = 600
    static let searchesPerError = 2
    static let minimumReading: TimeInterval = 60

    public func recentErrors(_ parameters: QueryParameters) throws -> String {
        try parameters.requireOnly(["since", "until", "limit"])
        let range = try parameters.timeRange(defaultSpan: 7_200)
        let limit = try parameters.limit(default: Self.errorLimit, max: 20)
        let moments = try database.moments.moments(
            from: range.since,
            to: range.until,
            newestFirst: true
        )
        let found = try searches(
            from: range.since,
            to: range.until.addingTimeInterval(Self.searchWindow),
            limit: 1_000,
            repeats: true
        )
        return Self.errorNote(moments, searches: found, limit: limit, timeZone: .current)
    }

    static func errorNote(
        _ moments: [Moment],
        searches: [WebSearchList.Search] = [],
        limit: Int,
        timeZone: TimeZone,
        detect: (String, String) -> [String] = { ErrorLineDetector.errors(in: $0, title: $1) }
    ) -> String {
        let clock = DayRecap.clockFormatter(timeZone)
        let found = errorsPerMoment(moments, detect: detect)
        var firstSeen: [String: Date] = [:]
        for (moment, errors) in zip(moments, found) {
            for error in errors {
                firstSeen[error] = min(firstSeen[error] ?? moment.timestamp, moment.timestamp)
            }
        }
        let oldestFirst = searches.sorted { $0.searchedAt < $1.searchedAt }
        let dwell = DwellEstimator.seconds(for: moments)
        var seen: Set<String> = []
        var lines: [String] = []
        var shownErrors = 0
        for (moment, errors) in zip(moments, found) where shownErrors < limit {
            for error in errors {
                guard shownErrors < limit, seen.insert(error).inserted else { continue }
                shownErrors += 1
                let shown = DayRecap.oneLine(error)
                lines.append(
                    "\(clock.string(from: moment.timestamp)) \(DayRecap.oneLine(moment.appName)): "
                        + shown
                )
                let start = firstSeen[error] ?? moment.timestamp
                lines += searchLines(after: start, in: oldestFirst)
                if let read = readingLine(after: start, moments: moments, dwell: dwell) {
                    lines.append(read)
                }
            }
        }
        guard !lines.isEmpty else { return "No error lines were on screen in that time." }
        let header =
            "Error lines seen on screen, newest first, times in \(timeZone.identifier):"
        return ([header] + lines).joined(separator: "\n")
    }

    static func errorsPerMoment(
        _ moments: [Moment],
        detect: (String, String) -> [String]
    ) -> [[String]] {
        var last: [String: (text: String, errors: [String])] = [:]
        return moments.map { moment in
            if let previous = last[moment.windowTitle], previous.text == moment.text {
                return previous.errors
            }
            let errors = detect(moment.text, moment.windowTitle)
            last[moment.windowTitle] = (moment.text, errors)
            return errors
        }
    }

    static func searchLines(after start: Date, in searches: [WebSearchList.Search]) -> [String] {
        let end = start.addingTimeInterval(searchWindow)
        var queries: Set<String> = []
        var lines: [String] = []
        for search in searches where search.searchedAt >= start && search.searchedAt <= end {
            guard lines.count < searchesPerError,
                queries.insert(search.query.lowercased()).inserted
            else { continue }
            let site = search.site.isEmpty ? "" : " on \(DayRecap.oneLine(search.site))"
            lines.append("  then searched \"\(DayRecap.oneLine(search.query))\"\(site)")
        }
        return lines
    }

    static func readingLine(
        after start: Date,
        moments: [Moment],
        dwell: [TimeInterval]
    ) -> String? {
        let end = start.addingTimeInterval(searchWindow)
        var totals: [String: (title: String, host: String, seconds: TimeInterval)] = [:]
        for (moment, seconds) in zip(moments, dwell)
        where moment.timestamp >= start && moment.timestamp <= end {
            guard let url = moment.url, WebSearch.query(in: url) == nil,
                ErrorLineDetector.errors(in: "", title: moment.windowTitle).isEmpty,
                let host = URLComponents(string: url)?.host
            else { continue }
            let key = host + "\n" + moment.windowTitle
            let total = (totals[key]?.seconds ?? 0) + seconds
            totals[key] = (moment.windowTitle, host, total)
        }
        guard let page = totals.values.max(by: { $0.seconds < $1.seconds }),
            page.seconds >= minimumReading
        else { return nil }
        let minutes = max(Int((page.seconds / 60).rounded()), 1)
        let title = DayRecap.oneLine(page.title)
        let host = DayRecap.oneLine(page.host)
        return "  then read \"\(title)\" (\(host)) for about \(minutes) min"
    }
}
