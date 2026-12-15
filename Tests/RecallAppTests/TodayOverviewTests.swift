import AppKit
import Foundation
import RecallCore
import Testing

@testable import RecallApp

private let start = Date(timeIntervalSince1970: 1_795_824_000)

private func moment(
    _ second: TimeInterval,
    _ app: String,
    _ title: String,
    until end: TimeInterval? = nil
) -> Moment {
    Moment(
        timestamp: start.addingTimeInterval(second),
        appName: app,
        bundleID: "com.example.\(app)",
        windowTitle: title,
        text: "",
        source: .accessibility,
        updatedAt: end.map { start.addingTimeInterval($0) }
    )
}

private let day = [
    moment(0, "Xcode", "Recall Today"),
    moment(60, "Xcode", "Recall Today"),
    moment(120, "Xcode", "Recall Today"),
    moment(180, "Terminal", "Recall Today", until: 300),
    moment(1_200, "Safari", "Weather forecast", until: 1_500),
]

@Test func todayAddsUpTimePerApp() {
    let today = TodayOverview(moments: day, away: [])
    #expect(today.total == 900)
    #expect(today.apps.map(\.name) == ["Terminal", "Safari", "Xcode"])
    #expect(today.apps.map(\.seconds) == [420, 300, 180])
    let fractions: [Double] = [1, 300.0 / 420.0, 180.0 / 420.0]
    #expect(today.apps.map(\.fraction) == fractions)
}

@Test func todayListsSessionsNewestFirstWithTheirTopApps() {
    let today = TodayOverview(moments: day, away: [])
    #expect(
        today.sessions == [
            TodayOverview.Session(
                start: start.addingTimeInterval(1_200),
                end: start.addingTimeInterval(1_500),
                name: "forecast weather",
                apps: ["Safari"]
            ),
            TodayOverview.Session(
                start: start,
                end: start.addingTimeInterval(300),
                name: "recall today",
                apps: ["Terminal", "Xcode"]
            ),
        ]
    )
}

@Test func timeAwayIsNotCounted() {
    let away = DateInterval(start: start.addingTimeInterval(1_200), duration: 300)
    let today = TodayOverview(moments: day, away: [away])
    #expect(today.total == 600)
    #expect(today.apps.map(\.name) == ["Terminal", "Xcode"])
    #expect(today.sessions.first?.apps == [])
}

@Test func sessionsKeepOnlyTheTopThreeApps() {
    let moments = [
        moment(0, "Notes", "Launch plan"),
        moment(30, "Mail", "Launch plan"),
        moment(90, "Xcode", "Launch plan"),
        moment(180, "Safari", "Launch plan", until: 190),
    ]
    let today = TodayOverview(moments: moments, away: [])
    #expect(today.sessions.count == 1)
    #expect(today.sessions.first?.apps == ["Xcode", "Mail", "Notes"])
}

@Test func emptyDayHasNothingToShow() {
    let today = TodayOverview(moments: [], away: [])
    #expect(today.total == 0)
    #expect(today.sessions.isEmpty)
    #expect(today.apps.isEmpty)
}

@Test func noticeSaysWhatToDo() {
    let empty = TodayOverview(moments: [], away: [])
    let full = TodayOverview(moments: day, away: [])
    #expect(notice(open: false, full) == .closed)
    #expect(notice(failed: true, full) == .unreadable)
    #expect(notice(paused: true, empty) == .paused)
    #expect(notice(empty) == .nothingYet)
    #expect(notice(nil) == nil)
    #expect(notice(full) == nil)
    #expect(notice(paused: true, full) == nil)
}

@Test(arguments: [
    (0.0, "under a minute"), (29, "under a minute"), (30, "1 min"), (900, "15 min"),
    (3_600, "1 h"), (3_900, "1 h 5 min"),
])
func durationReadsPlainly(seconds: TimeInterval, text: String) {
    #expect(TodayOverview.duration(seconds) == text)
}

@Test func menuOpensRecallAboveSearch() {
    let buttons = MenuModel.entries(for: MenuState()).compactMap { entry -> MenuButton? in
        if case .button(let button) = entry { return button }
        return nil
    }
    #expect(buttons.prefix(2).map(\.action) == [.openHome, .openSearchPage])
    #expect(buttons.first?.title == "Open Recall…")
}

@Test func homeListsTodaySearchAndStorage() {
    #expect(HomePage.allCases == [.today, .search, .storage])
    #expect(HomePage.allCases.map(\.title) == ["Today", "Search", "Storage"])
}

private func notice(
    open: Bool = true,
    failed: Bool = false,
    paused: Bool = false,
    _ today: TodayOverview?
) -> TodayOverview.Notice? {
    TodayOverview.notice(isOpen: open, failed: failed, isPaused: paused, overview: today)
}

@MainActor @Test func homeMenuQuitsClosesAndEdits() {
    let bar = HomeMenu.make()
    #expect(bar.items.map(\.title) == ["Recall", "File", "Edit"])
    let items = bar.items.compactMap(\.submenu).flatMap(\.items)
    #expect(items.map(\.keyEquivalent) == ["q", "w", "x", "c", "v", "a"])
    let actions: [Selector?] = [
        #selector(NSApplication.terminate(_:)),
        #selector(NSWindow.performClose(_:)),
        #selector(NSText.cut(_:)),
        #selector(NSText.copy(_:)),
        #selector(NSText.paste(_:)),
        #selector(NSText.selectAll(_:)),
    ]
    #expect(items.map(\.action) == actions)
    #expect(items.allSatisfy { $0.target == nil })
}
