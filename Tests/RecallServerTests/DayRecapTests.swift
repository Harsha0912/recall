import Foundation
import Testing

@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

private func at(_ hour: Int, _ minute: Int) -> Date {
    Date(timeIntervalSince1970: 1_764_288_000 + Double(hour * 3_600 + minute * 60))
}

@Test func aRecapGroupsAppsAndListsTheLongestWindowsAndSearches() {
    let visits = [
        WindowVisit(
            app: "Xcode",
            windowTitle: "Recall.xcodeproj",
            url: nil,
            firstSeen: at(9, 0),
            lastSeen: at(12, 30)
        ),
        WindowVisit(
            app: "Safari",
            windowTitle: "swift - Stack Overflow",
            url: "https://stackoverflow.com/q/1",
            firstSeen: at(10, 5),
            lastSeen: at(10, 20)
        ),
        WindowVisit(
            app: "Xcode",
            windowTitle: "Line one\nline two",
            url: nil,
            firstSeen: at(14, 0),
            lastSeen: at(14, 10)
        ),
    ]
    let searches = [
        WebSearchList.Search(query: "swift actors", site: "www.google.com", searchedAt: at(10, 4))
    ]

    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: visits,
        searches: searches,
        timeZone: utc
    )

    #expect(
        markdown == """
            # Recap for 2025-11-28

            Built by rules from the apps, windows and searches Recall saw. No model wrote it.

            ## Apps

            - Xcode: 09:00 to 14:10, 2 windows
            - Safari: 10:05 to 10:20, 1 window

            ## Windows, longest from first to last seen

            - Xcode: Recall.xcodeproj, 09:00 to 12:30
            - Safari: swift - Stack Overflow (stackoverflow.com), 10:05 to 10:20
            - Xcode: Line one line two, 14:00 to 14:10

            ## Searches

            - swift actors (www.google.com)
            """
    )
}

@Test func aLongTitleIsCutToOneShortLine() {
    let title = String(repeating: "a", count: 200)
    #expect(DayRecap.oneLine(title).count == DayRecap.titleLimit)
    #expect(DayRecap.oneLine(title).hasSuffix("…"))
    #expect(DayRecap.oneLine("  ") == "(untitled)")
}
