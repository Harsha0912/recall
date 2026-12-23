import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private struct Listed: WindowAddressSource {
    var frame: CGRect? = place
    var title: String?
    var shows: BrowserPage
    func address() -> String? { shows.address }
    func page() -> BrowserPage { shows }
}

private let place = CGRect(x: 40, y: 60, width: 900, height: 400)
private let chrome = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let song = BrowserPage.address("https://music.example.com")
private let bank = BrowserPage.address("https://bank.example.com/s")
private let rules = ExclusionList(
    bundleIDs: [],
    hosts: ["bank.example.com"],
    privateWindowMarkers: ["Incognito"]
)

private func window(_ id: UInt32, _ title: String) -> ScreenWindow {
    ScreenWindow(windowID: id, processID: 12, title: title, frame: place)
        .marked(by: chrome.bundleID)
}

private func planned(
    _ windows: [ScreenWindow],
    _ listed: [Listed],
    unreadAddress: UnreadAddressPolicy = .leaveOut
) -> CaptureFilterPlan {
    let reads = BrowserWindowAddresses.reads(
        windows: windows,
        inTime: { true },
        candidates: { _ in listed }
    )
    return CaptureFilterPlan.make(
        apps: [chrome],
        windows: windows,
        exclusions: rules,
        ownProcessID: 99,
        browserReads: reads,
        unreadAddress: unreadAddress
    )
}

@Test func aWindowThatCouldBeABlockedPageStaysOutOfTheTrial() {
    let unread = Listed(title: "Statement - Google Chrome", shows: .unread)
    let blocked = Listed(title: "Statement - Google Chrome", shows: bank)
    for listed in [[unread, blocked], [blocked, unread]] {
        let plan = planned([window(7, "Statement")], listed, unreadAddress: .keepLocalOnly)
        #expect(plan.localOnlyBrowserWindows.isEmpty)
        #expect(plan.exceptedWindowIDs == [7])
    }
    let known = planned([window(7, "Statement")], [unread], unreadAddress: .keepLocalOnly)
    #expect(known.localOnlyBrowserWindows == [7: "Statement"])
}

@Test func aWindowIsNotReadFromTheTwinThatPlaysSound() {
    let windows = [window(7, "Song \u{1F50A}"), window(8, "Song")]
    let listed = [
        Listed(title: "Song - Google Chrome", shows: song),
        Listed(title: "News - Google Chrome", shows: bank),
    ]
    let plan = planned(windows, listed)
    #expect(plan.clearedBrowserWindows.isEmpty)
    #expect(plan.exceptedWindowIDs == [7, 8])
}
