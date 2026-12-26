import Foundation
import RecallCore
import RecallKit

enum WeekReview {
    static let folderLimit = 10
    static let projectLimit = DayRecap.appLimit
    static let dayAppLimit = 3
    static let noProject = "No project"

    struct Project: Equatable, Sendable {
        var name: String
        var words: [String]
    }

    static func projects(folders text: String) -> [Project] {
        let folders = text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var projects: [Project] = []
        for folder in folders.prefix(folderLimit) {
            let names = ProjectNames.names(for: folder)
            guard let name = names.first,
                !projects.contains(where: { $0.name.lowercased() == name.lowercased() })
            else { continue }
            projects.append(Project(name: name, words: names.map { $0.lowercased() }))
        }
        return projects
    }

    static func key(_ moment: Moment, projects: [Project]) -> String? {
        let title = moment.windowTitle.lowercased()
        let url = moment.url?.lowercased() ?? ""
        let match = projects.first { project in
            project.words.contains { title.contains($0) || url.contains($0) }
        }
        return match?.name
    }

    static func markdown(
        days: [DateInterval],
        moments: [Moment],
        away: [DateInterval],
        projects: [Project],
        timeZone: TimeZone
    ) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd"
        let lastDay = last.end.addingTimeInterval(-1)
        let inWeek = moments.filter { $0.timestamp >= first.start && $0.timestamp < last.end }
        var lines = [
            "# Week of \(date.string(from: first.start)) to \(date.string(from: lastDay))",
            "",
            "Built by rules from the windows Recall saw. No model wrote it. Times are on "
                + "screen, with time away from the Mac left out.",
            "",
            "## Time per project",
            "",
        ]
        let rollup = WeekRollup.make(moments: inWeek, away: away) { moment in
            Self.key(moment, projects: projects)
        }
        lines += projectLines(rollup)
        if projects.isEmpty {
            lines += ["", "No folders were given, so no time is split by project."]
        }
        lines += ["", "## Days", ""]
        let label = RecallQueries.dayFormatter(timeZone)
        for day in days {
            let shown = inWeek.filter { $0.timestamp >= day.start && $0.timestamp < day.end }
            lines.append("- \(label.string(from: day.start)): " + dayLine(shown, away: away))
        }
        return lines.joined(separator: "\n")
    }

    static func projectLines(_ rollup: WeekRollup) -> [String] {
        guard rollup.total > 0 else { return ["- Nothing was recorded this week."] }
        let ranked = rollup.seconds.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        var lines = ranked.prefix(projectLimit).map { project in
            "- \(DayRecap.oneLine(project.key)): \(DayRecap.onScreen(project.value))"
        }
        let rest = ranked.dropFirst(projectLimit)
        if !rest.isEmpty {
            let seconds = rest.reduce(0.0) { $0 + $1.value }
            let projects = rest.count == 1 ? "project" : "projects"
            lines.append("- \(rest.count) more \(projects): \(DayRecap.onScreen(seconds))")
        }
        if rollup.unassigned > 0 {
            lines.append("- \(noProject): \(DayRecap.onScreen(rollup.unassigned))")
        }
        lines.append("- Total: \(DayRecap.onScreen(rollup.total))")
        return lines
    }

    static func dayLine(_ moments: [Moment], away: [DateInterval]) -> String {
        let estimates = DwellEstimator.seconds(for: moments, away: away)
        var byApp: [String: TimeInterval] = [:]
        for (moment, seconds) in zip(moments, estimates) where seconds > 0 {
            byApp[moment.appName, default: 0] += seconds
        }
        let total = byApp.values.reduce(0, +)
        guard total > 0 else { return "nothing recorded" }
        let apps = byApp.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .prefix(dayAppLimit)
            .map { DayRecap.oneLine($0.key) }
        return DayRecap.onScreen(total) + ", mostly " + apps.joined(separator: ", ")
    }
}
