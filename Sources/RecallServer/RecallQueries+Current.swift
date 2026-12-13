import Foundation
import RecallCore
import RecallKit
import RecallStorage

extension RecallQueries {
    static let currentMinutes = 30
    static let currentByteLimit = 1_300
    static let sessionHours = 4
    static let sessionLimit = 3
    static let readingDays = 3
    static let readingLimit = 3
    static let readingSearchLimit = 500
    static let readingLabelBytes = 60

    public func currentContext(_ parameters: QueryParameters) throws -> String {
        try parameters.requireOnly([])
        let note = try currentContext(minutes: Self.currentMinutes, until: parameters.now)
        let status = try? AppStatusFile.read(in: dataDirectory)
        let warning = status.flatMap { status in
            let isStale = status.isStale(now: parameters.now)
            return Self.captureWarning(
                status,
                isStale: isStale,
                now: parameters.now,
                timeZone: .current
            )
        }
        return ([warning].compactMap { $0 } + [note]).joined(separator: "\n")
    }

    public static func clockTime(_ date: Date, timeZone: TimeZone) -> String {
        DayRecap.clockFormatter(timeZone).string(from: date)
    }

    static func captureWarning(
        _ status: AppStatus,
        isStale: Bool,
        now: Date,
        timeZone: TimeZone
    ) -> String? {
        let clock = DayRecap.clockFormatter(timeZone)
        if isStale {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            guard let last = status.lastCaptureAt else {
                return "Note: Recall.app is not running, so nothing new was recorded."
            }
            var time = clock.string(from: last)
            if !calendar.isDate(last, inSameDayAs: now) {
                time = dayFormatter(timeZone).string(from: last) + " " + time
            }
            return "Note: Recall.app is not running, so nothing after \(time) was recorded."
        }
        switch status.state {
        case .starting, .recording:
            return nil
        case .paused:
            let until = status.pausedUntil.map { " until \(clock.string(from: $0))" } ?? ""
            return "Note: recording is paused\(until), so recent work may be missing."
        case .needsPermission:
            return "Note: Recall is missing a macOS permission, so recent work may be missing."
        case .error:
            return "Note: Recall reported a capture error, so recent work may be missing."
        }
    }

    public func currentContext(minutes: Int, until: Date = Date()) throws -> String {
        let since = until.addingTimeInterval(TimeInterval(-60 * minutes))
        let sessionStart = until.addingTimeInterval(TimeInterval(-3_600 * Self.sessionHours))
        let readingStart = until.addingTimeInterval(TimeInterval(-86_400 * Self.readingDays))
        let recentSearches = try searches(
            from: readingStart,
            to: until,
            limit: Self.readingSearchLimit,
            repeats: true
        )
        let searchedBefore = Set(
            try searches(from: readingStart, to: since, limit: Self.readingSearchLimit)
                .map { $0.query.lowercased() }
        )
        let recent = try database.moments.moments(
            from: sessionStart,
            to: until,
            withText: false
        )
        var sessions = SessionSplitter.split(recent)
        var lastActiveDay: Date?
        if sessions.isEmpty {
            (sessions, lastActiveDay) = try lastActiveDaySessions(before: sessionStart)
        }
        return Self.currentContext(
            minutes: minutes,
            visits: try database.moments.windowVisits(from: since, to: until, limit: 50),
            searches: try searches(from: since, to: until, limit: 20),
            searchedBefore: searchedBefore,
            sessions: sessions,
            lastActiveDay: lastActiveDay,
            reading: ReadingRanker.rank(
                recentSearches.map { (query: $0.query, date: $0.searchedAt) },
                now: until,
                limit: Self.readingLimit
            ),
            handles: Handles.find(in: recent),
            timeZone: .current
        )
    }

    private func lastActiveDaySessions(before end: Date) throws -> ([WorkSession], Date?) {
        guard
            let newest = try database.moments.moments(
                from: .distantPast,
                to: end,
                limit: 1,
                newestFirst: true,
                withText: false
            ).first
        else {
            return ([], nil)
        }
        let day = Calendar.current.startOfDay(for: newest.timestamp)
        let moments = try database.moments.moments(from: day, to: end, withText: false)
        return (SessionSplitter.split(moments), day)
    }

    static func currentContext(
        minutes: Int,
        visits: [WindowVisit],
        searches: [WebSearchList.Search],
        searchedBefore: Set<String> = [],
        sessions: [WorkSession] = [],
        lastActiveDay: Date? = nil,
        reading: [ReadingCluster] = [],
        handles: [Handle] = [],
        timeZone: TimeZone
    ) -> String {
        let clock = DayRecap.clockFormatter(timeZone)
        let sessionNote =
            sessionLines(sessions, lastActiveDay: lastActiveDay, clock: clock, timeZone: timeZone)
            + handleLines(handles, clock: clock)
            + readingLines(reading, timeZone: timeZone)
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
        let fresh = searches.filter { !searchedBefore.contains($0.query.lowercased()) }
        let typed = fresh.map { search -> (at: Date, line: String) in
            let line =
                "searched \"\(DayRecap.oneLine(search.query))\" on \(DayRecap.oneLine(search.site))"
            return (at: search.searchedAt, line: line)
        }
        let entries = (pages + typed).sorted { first, second in
            first.at != second.at ? first.at > second.at : first.line < second.line
        }
        guard !entries.isEmpty else {
            return (sessionNote + ["Nothing was recorded in the last \(minutes) minutes."])
                .joined(separator: "\n")
        }
        let header =
            (sessionNote + [
                "Last \(minutes) minutes of windows and pages opened and searches made, "
                    + "newest first, times in \(timeZone.identifier), no screen text:"
            ]).joined(separator: "\n")
        let all = entries.map { "\(clock.string(from: $0.at)) \($0.line)" }
        var shown = all
        while !shown.isEmpty,
            note(header, shown, leftOut: all.count - shown.count).utf8.count > currentByteLimit
        {
            shown.removeLast()
        }
        return note(header, shown, leftOut: all.count - shown.count)
    }

    static func sessionLines(
        _ sessions: [WorkSession],
        lastActiveDay: Date? = nil,
        clock: DateFormatter,
        timeZone: TimeZone
    ) -> [String] {
        let newest = sessions.suffix(sessionLimit).reversed()
        guard !newest.isEmpty else { return [] }
        let lines = newest.map { session in
            "\(clock.string(from: session.start)) to \(clock.string(from: session.end)): "
                + DayRecap.oneLine(session.name)
        }
        let span =
            lastActiveDay.map {
                "on \(dayFormatter(timeZone).string(from: $0)), the last day with activity"
            } ?? "in the last \(sessionHours) hours"
        let header = "Work sessions \(span), newest first, times in \(timeZone.identifier):"
        return [header] + lines
    }

    static func handleLines(_ handles: [Handle], clock: DateFormatter) -> [String] {
        guard !handles.isEmpty else { return [] }
        let names = handles.map { handle in
            "\(shortLabel(handle.name)) (\(clock.string(from: handle.lastSeen)))"
        }
        return ["Open in the last \(sessionHours) hours: " + names.joined(separator: ", ")]
    }

    static func readingLines(_ clusters: [ReadingCluster], timeZone: TimeZone) -> [String] {
        guard !clusters.isEmpty else { return [] }
        let day = dayFormatter(timeZone)
        let lines = clusters.map { cluster in
            let times = cluster.count == 1 ? "1 search" : "\(cluster.count) searches"
            return "- \(shortLabel(cluster.label)): \(times), last "
                + day.string(from: cluster.lastSearched)
        }
        return ["Researching in the last \(readingDays) days, top topics first:"] + lines
    }

    static func shortLabel(_ label: String) -> String {
        var short = String.UnicodeScalarView()
        for scalar in DayRecap.oneLine(label).unicodeScalars {
            guard String(short).utf8.count + scalar.utf8.count <= readingLabelBytes else {
                return String(short) + "…"
            }
            short.append(scalar)
        }
        return String(short)
    }

    private static func dayFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM d"
        return formatter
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
