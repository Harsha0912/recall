import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let apps = [
    ScreenApp(processID: 10, bundleID: "test.notes", name: "Notes", kind: .other),
    ScreenApp(processID: 12, bundleID: "test.browser", name: "Browser", kind: .browser),
    ScreenApp(processID: 13, bundleID: "test.recall"),
]

private let page = CGRect(x: 0, y: 0, width: 800, height: 600)

private func window(
    _ id: UInt32,
    _ title: String,
    of processID: Int32 = 12,
    isOnScreen: Bool = true
) -> ScreenWindow {
    ScreenWindow(
        windowID: id,
        processID: processID,
        title: title,
        frame: page,
        isOnScreen: isOnScreen
    )
}

private func reads(_ addresses: [UInt32: String]) -> BrowserWindowReads {
    BrowserWindowReads(
        addresses: addresses,
        accessibilityTitles: addresses.mapValues { _ in ["Page"] }
    )
}

private func plan(
    _ windows: [ScreenWindow],
    _ browserReads: BrowserWindowReads,
    apps: [ScreenApp] = apps,
    exclusions: ExclusionList = .defaults,
    titleReads: WindowTitleReads = WindowTitleReads(),
    recordingEvidence: Bool = false,
    isOn: Bool = true
) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: exclusions,
        ownProcessID: 13,
        browserReads: browserReads,
        titleReads: titleReads,
        recordingEvidence: recordingEvidence,
        checkedBrowserWindows: isOn
    )
}

private let desk = [
    window(100, "Groceries", of: 10), window(200, "Docs"), window(201, ""), window(202, "Other"),
    window(203, "Away", isOnScreen: false),
]
private let docs = reads([
    200: "https://example.com", 201: "https://example.com", 203: "https://example.com",
])

@Test func onlyCheckedWindowsOfABrowserAreNamed() {
    let named = plan(desk, docs)
    #expect(named.windowByWindow == [12])
    #expect(named.shownWindows == [200: 12])
    #expect(named.shownWindowIDs == [200])
    #expect(named.clearedBrowserWindows == [200: "Docs"])
    #expect(named.exceptedWindowIDs == [])
    #expect(named.includedProcessIDs == [10, 12])
    #expect(named.streamProcessIDs == [10])
}

@Test func anExcludedSiteOrAPrivateWindowIsNeverNamed() {
    var exclusions = ExclusionList.defaults
    exclusions.hosts.append("example.com")
    #expect(plan(desk, docs, exclusions: exclusions).shownWindows == [:])
    var hidden = docs
    hidden.accessibilityTitles[200] = ["Docs (Incognito)"]
    #expect(plan(desk, hidden).shownWindows == [:])
    var untrusted = docs
    untrusted.trusted = false
    #expect(plan(desk, untrusted).shownWindows == [:])
}

@Test func withTheSwitchOffTheFilterIsBuiltAsBefore() {
    let before = CaptureFilterPlan.make(
        apps: apps,
        windows: desk,
        exclusions: .defaults,
        ownProcessID: 13,
        browserReads: docs
    )
    #expect(plan(desk, docs, isOn: false) == before)
    #expect(before.windowByWindow == [])
    #expect(before.shownWindowIDs == [])
    #expect(before.streamProcessIDs == [10, 12])
    #expect(before.exceptedWindowIDs == [202, 203])
}

@Test func theTwoWaysAreNeverMixed() {
    let off = plan(desk, docs, isOn: false)
    #expect(plan(desk, docs, recordingEvidence: true).windowByWindow == [])
    #expect(plan(desk, docs, recordingEvidence: true).exceptedWindowIDs == off.exceptedWindowIDs)

    let hiding = desk + [window(101, "Private Browsing", of: 10)]
    #expect(plan(hiding, docs) == plan(hiding, docs, isOn: false))
    #expect(plan(hiding, docs).exceptedWindowIDs == [101, 202, 203])

    let unread = WindowTitleReads(unread: [100])
    #expect(plan(desk, docs, titleReads: unread).windowByWindow == [])

    let noBrowser = Array(apps.prefix(1))
    #expect(
        plan(desk, docs, apps: noBrowser) == plan(desk, docs, apps: noBrowser, isOn: false)
    )
}

@Test func aHiddenWindowOfAnAppThatIsNotListedDoesNotMatter() {
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("test.notes")
    let named = plan(
        desk + [window(101, "Private Browsing", of: 10)],
        docs,
        exclusions: exclusions
    )
    #expect(named.windowByWindow == [12])
    #expect(named.streamProcessIDs == [])
}
