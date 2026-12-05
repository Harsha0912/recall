import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private let apps = [
    ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
    ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome"),
]

private func privacy(
    chromeWindows: [ScreenWindow],
    urls: [UInt32: String],
    unreadable: Set<UInt32> = [],
    trusted: Bool = true
) -> AudioPrivacy {
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("com.example.Telehealth")
    exclusions.hosts.append("bank.example.com")
    let windows = [ScreenWindow(windowID: 1, processID: 10, title: "Groceries")] + chromeWindows
    return AudioPrivacySurvey.privacy(
        apps: apps,
        windows: windows,
        reads: BrowserWindowReads(addresses: urls, unreadable: unreadable, trusted: trusted),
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
    #expect(reads.addresses.isEmpty && reads.unreadable.isEmpty)
    #expect(reads.facts[2]?.listed == false)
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
        layer: 101
    )
    #expect(
        !privacy(chromeWindows: [docs, tooltip, raised], urls: [2: "https://docs.example.com"])
            .browserInDoubt
    )
}

@Test func theSilenceSaysWhyAndNamesTheAppButNeverTheTitleOrAddress() {
    let incognito = privacy(
        chromeWindows: [ScreenWindow(windowID: 3, processID: 12, title: "New Incognito Tab")],
        urls: [:]
    )
    #expect(incognito.doubt?.reason == "a private window in Google Chrome")
    let blocked = privacy(
        chromeWindows: [ScreenWindow(windowID: 3, processID: 12, title: "Account")],
        urls: [3: "https://bank.example.com/home"]
    )
    #expect(blocked.doubt?.reason == "a blocked site in Google Chrome")
    let unread = privacy(chromeWindows: [docs], urls: [:], unreadable: [2])
    #expect(unread.doubt?.reason == "a Google Chrome window that could not be read")
    let untrusted = privacy(chromeWindows: [docs], urls: [:], unreadable: [2], trusted: false)
    #expect(untrusted.doubt?.reason == "Accessibility is not granted")
    for reason in [incognito, blocked, unread, untrusted].compactMap(\.doubt?.reason) {
        #expect(!reason.contains("Incognito") && !reason.contains("Account"))
        #expect(!reason.contains("bank") && !reason.contains("Docs"))
    }
    #expect(
        privacy(chromeWindows: [docs], urls: [2: "https://docs.example.com"]).doubt == nil
    )
}

@Test func anUnreadPictureInPictureOrPopupWindowSilencesTheBrowser() {
    let pictureInPicture = ScreenWindow(
        windowID: 3,
        processID: 12,
        title: "",
        frame: CGRect(x: 900, y: 600, width: 400, height: 225),
        layer: 3
    )
    #expect(
        privacy(chromeWindows: [docs, pictureInPicture], urls: [2: "https://docs.example.com"])
            .browserInDoubt
    )
    let smallPopup = ScreenWindow(
        windowID: 4,
        processID: 12,
        title: "Sign in",
        frame: CGRect(x: 10, y: 10, width: 90, height: 90)
    )
    #expect(
        privacy(chromeWindows: [docs, smallPopup], urls: [2: "https://docs.example.com"])
            .browserInDoubt
    )
}

@Test func aPrivateWindowAndABlockedSiteAreBothNamed() {
    let both = privacy(
        chromeWindows: [
            ScreenWindow(windowID: 3, processID: 12, title: "Docs (Incognito)"),
            ScreenWindow(windowID: 4, processID: 12, title: "Account"),
        ],
        urls: [3: "https://docs.example.com", 4: "https://bank.example.com/home"]
    )

    #expect(both.reason == "a private window in Google Chrome and a blocked site in Google Chrome")
}

@Test func anUnreadWindowBesideABlockedSiteIsNamedToo() {
    let both = privacy(
        chromeWindows: [docs, ScreenWindow(windowID: 4, processID: 12, title: "Account")],
        urls: [4: "https://bank.example.com/home"],
        unreadable: [2]
    )

    #expect(
        both.reason
            == "a blocked site in Google Chrome and a Google Chrome window that could not be read"
    )
}
