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

@Test func aTitleOfStackedAccentsIsStillCutShort() {
    let title = "a" + String(repeating: "\u{0301}", count: 50_000)
    #expect(DayRecap.oneLine(title).unicodeScalars.count <= DayRecap.titleLimit)
}

@Test func controlAndDirectionCharactersDoNotReachTheRecap() {
    let line = DayRecap.oneLine("Sa\u{1B}[31mfari\tinvoice\u{202E}fdp.exe\u{2066}")
    #expect(line == "Sa [31mfari invoicefdp.exe")
}

@Test func aLongHostIsCutLikeATitle() {
    let host = String(repeating: "h", count: 4_000) + ".com"
    let visit = WindowVisit(
        app: "Safari",
        windowTitle: "Page",
        url: "https://\(host)/",
        firstSeen: at(9, 0),
        lastSeen: at(9, 5)
    )
    let search = WebSearchList.Search(query: "q", site: host, searchedAt: at(9, 0))
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: [visit],
        searches: [search],
        timeZone: utc
    )
    #expect(markdown.utf8.count < 1_000)
}

@Test func appsWithTheSameTimeAreListedInNameOrder() {
    let visits = (0..<10).reversed().map {
        WindowVisit(
            app: "App\($0)",
            windowTitle: "t",
            url: nil,
            firstSeen: at(9, 0),
            lastSeen: at(9, 0)
        )
    }
    let markdown = DayRecap.markdown(day: "2025-11-28", visits: visits, searches: [], timeZone: utc)
    let apps = markdown.split(separator: "\n").filter {
        $0.hasPrefix("- App") && $0.hasSuffix("window")
    }
    #expect(apps.map { $0.prefix(6) } == (0..<8).map { "- App\($0)" })
}
