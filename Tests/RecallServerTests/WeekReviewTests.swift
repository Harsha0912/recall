import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallServer

private let utc = TimeZone(identifier: "UTC") ?? .current
private let weekStart = Date(timeIntervalSince1970: 1_764_288_000)

private func at(day: Int, _ hour: Int, _ minute: Int) -> Date {
    weekStart.addingTimeInterval(Double(day * 86_400 + hour * 3_600 + minute * 60))
}

private func moment(_ app: String, _ title: String, from start: Date, minutes: Double) -> Moment {
    Moment(
        timestamp: start,
        appName: app,
        bundleID: app,
        windowTitle: title,
        text: "",
        source: .accessibility,
        updatedAt: start.addingTimeInterval(minutes * 60)
    )
}

private let week = (0..<7).map { day in
    DateInterval(start: at(day: day, 0, 0), duration: 86_400)
}

@Test func theWeekListsProjectsLongestFirstThenNoProjectThenEachDay() {
    let projects = WeekReview.projects(
        folders: "/Users/sam/Code/alpha, /Users/sam/Code/beta\n/Users/sam/Code/gamma,,"
    )
    let moments = [
        moment("Xcode", "alpha - main.swift", from: at(day: 0, 9, 0), minutes: 30),
        moment("Terminal", "Beta: zsh", from: at(day: 0, 10, 0), minutes: 30),
        moment("Mail", "Inbox", from: at(day: 0, 11, 0), minutes: 20),
        moment("Xcode", "gamma.xcodeproj", from: at(day: 1, 9, 0), minutes: 60),
    ]

    let text = WeekReview.markdown(
        days: week,
        moments: moments,
        away: [],
        projects: projects,
        timeZone: utc
    )

    #expect(projects.map(\.name) == ["alpha", "beta", "gamma"])
    #expect(text.hasPrefix("# Week of 2025-11-28 to 2025-12-04"))
    let expected = [
        "## Time per project",
        "",
        "- gamma: about 60 min",
        "- alpha: about 35 min",
        "- beta: about 35 min",
        "- No project: about 25 min",
        "- Total: about 155 min",
        "",
        "## Days",
        "",
        "- Fri Nov 28: about 90 min, mostly Terminal, Xcode, Mail",
        "- Sat Nov 29: about 60 min, mostly Xcode",
        "- Sun Nov 30: nothing recorded",
    ].joined(separator: "\n")
    #expect(text.contains(expected))
    #expect(text.hasSuffix("- Thu Dec 4: nothing recorded"))
    #expect(!text.contains("No folders were given"))
}

@Test func timeAwayAndMomentsBeforeTheWeekAreLeftOut() {
    let projects = WeekReview.projects(folders: "/Users/sam/Code/alpha")
    let moments = [
        moment("Xcode", "alpha", from: at(day: -1, 9, 0), minutes: 60),
        moment("Xcode", "alpha", from: at(day: 2, 9, 0), minutes: 60),
    ]
    let away = [DateInterval(start: at(day: 2, 9, 30), duration: 1_800)]

    let text = WeekReview.markdown(
        days: week,
        moments: moments,
        away: away,
        projects: projects,
        timeZone: utc
    )

    #expect(text.contains("- alpha: about 30 min\n- Total: about 30 min"))
    #expect(text.contains("- Sun Nov 30: about 30 min, mostly Xcode"))
}

@Test func withoutFoldersAllTimeIsNoProjectAndTheReviewSaysSo() {
    let moments = [moment("Xcode", "alpha", from: at(day: 0, 9, 0), minutes: 10)]

    let text = WeekReview.markdown(
        days: week,
        moments: moments,
        away: [],
        projects: WeekReview.projects(folders: " "),
        timeZone: utc
    )
    let empty = WeekReview.markdown(
        days: week,
        moments: [],
        away: [],
        projects: [],
        timeZone: utc
    )

    #expect(text.contains("- No project: about 10 min\n- Total: about 10 min"))
    #expect(text.contains("No folders were given, so no time is split by project."))
    #expect(empty.contains("- Nothing was recorded this week."))
    #expect(empty.hasSuffix("- Thu Dec 4: nothing recorded"))
}

@Test func theWeekShowsEightProjectsAndFoldsTheRest() {
    let moments = (0..<10).map { index in
        moment("Xcode", "p\(index)", from: at(day: 0, index, 0), minutes: Double(index + 1))
    }

    let rollup = WeekRollup.make(moments: moments) { $0.windowTitle }
    let lines = WeekReview.projectLines(rollup)

    #expect(
        lines == [
            "- p8: about 14 min",
            "- p7: about 13 min",
            "- p6: about 12 min",
            "- p5: about 11 min",
            "- p4: about 10 min",
            "- p9: about 10 min",
            "- p3: about 9 min",
            "- p2: about 8 min",
            "- 2 more projects: about 13 min",
            "- Total: about 100 min",
        ]
    )
}

@Test func theWeekFoldsASingleProjectWithoutAPlural() {
    let moments = (0..<9).map { index in
        moment("Xcode", "p\(index)", from: at(day: 0, index, 0), minutes: 1)
    }
    let lines = WeekReview.projectLines(WeekRollup.make(moments: moments) { $0.windowTitle })
    #expect(lines.contains { $0.hasPrefix("- 1 more project: ") })
    #expect(!lines.contains { $0.contains("projects") })
}

@Test func aProjectNamedTwiceIsListedOnce() {
    let projects = WeekReview.projects(folders: "/Users/sam/Code/Alpha,/Users/sam/old/alpha")

    #expect(projects == [WeekReview.Project(name: "Alpha", words: ["alpha"])])
    #expect(
        WeekReview.key(
            moment("Safari", "Pull requests", from: weekStart, minutes: 1),
            projects: projects
        ) == nil
    )
    var page = moment("Safari", "Pull requests", from: weekStart, minutes: 1)
    page.url = "https://github.com/sam/ALPHA/pulls"
    #expect(WeekReview.key(page, projects: projects) == "Alpha")
}
