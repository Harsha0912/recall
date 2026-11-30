import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let apps = [
    ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
    ScreenApp(processID: 12, bundleID: "com.google.Chrome"),
]

private func privacy(
    chromeWindows: [ScreenWindow],
    urls: [UInt32: String],
    unreadable: Set<UInt32> = []
) -> AudioPrivacy {
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("com.example.Telehealth")
    exclusions.hosts.append("bank.example.com")
    let windows = [ScreenWindow(windowID: 1, processID: 10, title: "Groceries")] + chromeWindows
    return AudioPrivacySurvey.privacy(
        apps: apps,
        windows: windows,
        reads: BrowserWindowReads(addresses: urls, unreadable: unreadable),
        exclusions: exclusions
    )
}

private let docs = ScreenWindow(windowID: 2, processID: 12, title: "Docs")

@Test func aPrivateWindowSilencesTheBrowserEvenUnread() {
    let incognito = privacy(
        chromeWindows: [
            docs, ScreenWindow(windowID: 3, processID: 12, title: "New Incognito Tab"),
        ],
        urls: [2: "https://docs.example.com"]
    )
    #expect(incognito.browserInDoubt)
    #expect(incognito.excludedBundleIDs.contains("com.example.Telehealth"))
}

@Test func aBlockedSiteSilencesTheBrowserEvenBesideAnAllowedWindow() {
    let blocked = privacy(
        chromeWindows: [docs, ScreenWindow(windowID: 3, processID: 12, title: "Account")],
        urls: [2: "https://docs.example.com", 3: "https://bank.example.com/home"]
    )
    #expect(blocked.browserInDoubt)
}

@Test func aWindowThatCouldNotBeReadSilencesTheBrowser() {
    let unreadable = privacy(chromeWindows: [docs], urls: [:], unreadable: [2])
    #expect(unreadable.browserInDoubt)
}

@Test func windowsThatReadAsAllowedDoNotSilenceTheBrowser() {
    let clear = privacy(
        chromeWindows: [docs, ScreenWindow(windowID: 3, processID: 12, title: "Mail")],
        urls: [2: "https://docs.example.com", 3: "https://mail.example.com"]
    )
    #expect(!clear.browserInDoubt)
}

private let normalFrame = CGRect(x: 0, y: 0, width: 800, height: 600)

@Test func aNormalWindowAccessibilityNeverListedSilencesTheBrowser() {
    let otherSpace = ScreenWindow(
        windowID: 3,
        processID: 12,
        title: "Docs",
        frame: normalFrame,
        isOnScreen: false
    )
    #expect(
        privacy(chromeWindows: [docs, otherSpace], urls: [2: "https://docs.example.com"])
            .browserInDoubt
    )
}

@Test func aRunningBrowserWithNoWindowsFromAccessibilityIsSilenced() {
    let onlyWindow = ScreenWindow(windowID: 2, processID: 12, title: "Docs", frame: normalFrame)
    let reads = BrowserWindowAddresses.reads(
        windows: [onlyWindow],
        inTime: { true },
        candidates: { _ in [AXBrowserWindow]() }
    )
    #expect(reads == BrowserWindowReads())
    #expect(privacy(chromeWindows: [onlyWindow], urls: reads.addresses).browserInDoubt)
}

@Test func smallAndRaisedHelperWindowsDoNotSilenceTheBrowser() {
    let tooltip = ScreenWindow(
        windowID: 3,
        processID: 12,
        title: "",
        frame: CGRect(x: 10, y: 10, width: 240, height: 24)
    )
    let raised = ScreenWindow(
        windowID: 4,
        processID: 12,
        title: "",
        frame: normalFrame,
        layer: 3
    )
    #expect(
        !privacy(chromeWindows: [docs, tooltip, raised], urls: [2: "https://docs.example.com"])
            .browserInDoubt
    )
}
