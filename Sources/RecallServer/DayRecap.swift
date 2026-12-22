import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum DayRecap {
    static let appLimit = 8
    static let windowLimit = 8
    static let titleLimit = 80
    static let talkLimit = 6
    static let talkGap: TimeInterval = 300

    static func markdown(
        day: String,
        visits: [WindowVisit],
        moments: [Moment],
        away: [DateInterval] = [],
        speech: [TranscriptRecord] = [],
        searches: [WebSearchList.Search],
        timeZone: TimeZone
    ) -> String {
        var lines = [
            "# Recap for \(day)",
            "",
            "Built by rules from apps, windows, speech and searches Recall saw. No model wrote it.",
        ]
        guard !visits.isEmpty || !speech.isEmpty || !searches.isEmpty else {
            return (lines + ["", "Nothing was recorded on this day."]).joined(separator: "\n")
        }
        let clock = clockFormatter(timeZone)
        let dwell = dwellByWindow(moments, away: away)
        func seen(_ visit: WindowVisit) -> TimeInterval {
            dwell[WindowKey(app: visit.app, title: visit.windowTitle, url: visit.url)] ?? 0
        }
        func span(_ first: Date, _ last: Date) -> String {
            if timeZone.secondsFromGMT(for: first) != timeZone.secondsFromGMT(for: last) {
                let zoned = clockFormatter(timeZone)
                zoned.dateFormat = "HH:mm XXX"
                return "\(zoned.string(from: first)) to \(zoned.string(from: last))"
            }
            return "\(clock.string(from: first)) to \(clock.string(from: last))"
        }

        lines += ["", "## Apps", ""]
        let byApp = Dictionary(grouping: visits, by: \.app)
        let apps = byApp.map { app, visits in
            (
                app: app,
                first: visits.map(\.firstSeen).min() ?? .distantPast,
                last: visits.map(\.lastSeen).max() ?? .distantPast,
                seconds: visits.reduce(0) { $0 + seen($1) },
                windows: visits.count
            )
        }
        let ranked = apps.sorted { ($1.seconds, $0.app) < ($0.seconds, $1.app) }
        for app in ranked.prefix(appLimit) {
            let windows = app.windows == 1 ? "1 window" : "\(app.windows) windows"
            lines.append("- \(oneLine(app.app)): \(span(app.first, app.last)), \(windows)")
        }

        lines += ["", "## Windows, most time on screen", ""]
        let longest = visits.sorted { seen($0) > seen($1) }
        for visit in longest.prefix(windowLimit) {
            let shown = title(visit.windowTitle, app: visit.app)
            var line = "- \(oneLine(visit.app)): \(oneLine(shown))"
            if let host = visit.url.flatMap({ URLComponents(string: $0)?.host }), !host.isEmpty {
                line += " (\(oneLine(host)))"
            }
            lines.append(line + ", \(onScreen(seen(visit)))")
        }

        let talks = conversations(speech)
        if !talks.isEmpty {
            lines += ["", "## Speech", ""]
            let kept = talks.sorted { ($1.count, $0[0].startedAt) < ($0.count, $1[0].startedAt) }
                .prefix(talkLimit)
                .sorted { $0[0].startedAt < $1[0].startedAt }
            for talk in kept {
                let end = talk.map(\.endedAt).max() ?? .distantPast
                let labels = Set(
                    talk.compactMap { $0.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                )
                var line = "- \(span(talk[0].startedAt, end)): \(talk.count) "
                line += talk.count == 1 ? "line" : "lines"
                if labels.count > 1 { line += ", \(labels.count) speaker labels" }
                lines.append(line)
            }
            if talks.count > kept.count {
                lines.append("- and \(talks.count - kept.count) more")
            }
            lines += ["", "Use get_transcript with since and until to read speech by start time."]
        }

        if !searches.isEmpty {
            lines += ["", "## Searches", ""]
            lines += searches.map { "- \(oneLine($0.query)) (\(oneLine($0.site)))" }
        }
        return lines.joined(separator: "\n")
    }

    static func conversations(_ speech: [TranscriptRecord]) -> [[TranscriptRecord]] {
        var talks: [[TranscriptRecord]] = []
        var lastEnd = Date.distantPast
        for record in speech.sorted(by: { $0.startedAt < $1.startedAt }) {
            if talks.isEmpty || record.startedAt.timeIntervalSince(lastEnd) >= talkGap {
                talks.append([record])
            } else {
                talks[talks.count - 1].append(record)
            }
            lastEnd = max(lastEnd, record.endedAt)
        }
        return talks
    }

    struct WindowKey: Hashable {
        var app: String
        var title: String
        var url: String?
    }

    static func dwellByWindow(
        _ moments: [Moment],
        away: [DateInterval]
    ) -> [WindowKey: TimeInterval] {
        var totals: [WindowKey: TimeInterval] = [:]
        let estimates = DwellEstimator.seconds(for: moments, away: away)
        for (moment, seconds) in zip(moments, estimates) {
            let key = WindowKey(app: moment.appName, title: moment.windowTitle, url: moment.url)
            totals[key, default: 0] += seconds
        }
        return totals
    }

    static func title(_ title: String, app: String) -> String {
        guard !app.isEmpty, let suffix = title.range(of: " - \(app)", options: .backwards)
        else {
            return title
        }
        return String(title[..<suffix.lowerBound])
    }

    static func onScreen(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 1 ? "under a minute" : "about \(minutes) min"
    }

    static func shortOnScreen(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 1 ? "<1 min" : "\(minutes) min"
    }

    static func oneLine(_ text: String, keepIfWithinBytes: Int = 0) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !scalar.properties.isBidiControl {
            kept.append(scalar.properties.generalCategory == .control ? "\n" : scalar)
        }
        let flat = String(kept).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let scalars = flat.unicodeScalars
        guard scalars.count > titleLimit, flat.utf8.count > keepIfWithinBytes else {
            return flat.isEmpty ? "(untitled)" : flat
        }
        return String(String.UnicodeScalarView(scalars.prefix(titleLimit - 1))) + "…"
    }

    static func clockFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter
    }
}
