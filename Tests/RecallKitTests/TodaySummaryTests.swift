import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private func visit(_ app: String, url: String? = nil, at date: Date) -> Moment {
    Moment(
        timestamp: date,
        appName: app,
        bundleID: "com.example.\(app)",
        windowTitle: app,
        url: url,
        text: "text in \(app)",
        source: .accessibility
    )
}

@Test func todayCountsAppsAndDistinctWebSearchesSinceMidnight() throws {
    let calendar = Calendar.current
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-today-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()).moments
    let now = try #require(calendar.date(bySettingHour: 15, minute: 0, second: 0, of: Date()))
    let morning = now.addingTimeInterval(-3_600 * 5)
    let earlier = now.addingTimeInterval(-60)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))

    try store.insert(visit("Xcode", at: morning))
    try store.insert(
        visit("Safari", url: "https://www.google.com/search?q=swift+menus", at: morning)
    )
    try store.insert(
        visit("Safari", url: "https://www.google.com/search?q=Swift+Menus&hl=en", at: earlier)
    )
    try store.insert(visit("Safari", url: "https://duckduckgo.com/?q=sqlite", at: earlier))
    try store.insert(visit("", at: earlier))
    try store.insert(visit("Slack", at: yesterday))

    let today = try TodaySummary.read(from: store, now: now)

    #expect(today == TodaySummary(apps: 2, searches: 2))
    #expect(today.line == "Today: 2 apps, 2 web searches")
    #expect(TodaySummary(apps: 1, searches: 1).line == "Today: 1 app, 1 web search")
}
