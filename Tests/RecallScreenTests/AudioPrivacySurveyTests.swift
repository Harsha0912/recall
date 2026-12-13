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
        reads: BrowserWindowReads(
            addresses: urls,
            unreadable: unreadable,
            trusted: trusted,
            accessibilityTitles: urls.mapValues { _ in ["Page - Google Chrome"] }
        ),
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

private let fullWindow = CGRect(x: 0, y: 25, width: 2_056, height: 1_168)
private let stripFrame = CGRect(x: 0, y: 25, width: 2_056, height: 158)

@Test func aCompanionStripOfAReadWindowRaisesNoDoubt() {
    let page = ScreenWindow(windowID: 5, processID: 12, title: "Docs", frame: fullWindow)
    let strip = ScreenWindow(
        windowID: 6,
        processID: 12,
        title: "",
        frame: stripFrame,
        isOnScreen: false
    )
    let titledStrip = ScreenWindow(windowID: 7, processID: 12, title: "Docs", frame: stripFrame)

    let result = privacy(
        chromeWindows: [page, strip, titledStrip],
        urls: [5: "https://docs.example.com"],
        unreadable: [6, 7]
    )

    #expect(!result.browserInDoubt)
}

@Test func aShortWindowWithNoTallTwinStillRaisesDoubt() {
    let alone = ScreenWindow(windowID: 6, processID: 12, title: "Player", frame: stripFrame)
    let shifted = ScreenWindow(
        windowID: 7,
        processID: 12,
        title: "Docs",
        frame: CGRect(x: 40, y: 25, width: 2_056, height: 1_168)
    )

    #expect(privacy(chromeWindows: [alone], urls: [:], unreadable: [6]).browserInDoubt)
    #expect(
        privacy(chromeWindows: [shifted, alone], urls: [7: "https://docs.example.com"])
            .browserInDoubt
    )
}

@Test func aSmallPopupThatCanShowAPageStillRaisesDoubt() {
    let popup = ScreenWindow(
        windowID: 8,
        processID: 12,
        title: "",
        frame: CGRect(x: 300, y: 300, width: 320, height: 200)
    )

    #expect(privacy(chromeWindows: [popup], urls: [:], unreadable: [8]).browserInDoubt)
}

@Test func aTinyWindowRaisesNoDoubtButAPrivateOneStillDoes() {
    let tiny = ScreenWindow(
        windowID: 9,
        processID: 12,
        title: "Status",
        frame: CGRect(x: 10, y: 10, width: 300, height: 40)
    )
    let tinyPrivate = ScreenWindow(
        windowID: 10,
        processID: 12,
        title: "New Incognito Tab",
        frame: CGRect(x: 10, y: 10, width: 300, height: 40)
    )

    #expect(!privacy(chromeWindows: [tiny], urls: [:], unreadable: [9]).browserInDoubt)
    #expect(
        privacy(chromeWindows: [tinyPrivate], urls: [:], unreadable: [10]).doubt
            == .privateWindow(app: "Google Chrome")
    )
}

@Test func doubtsAreKeptPerBrowserWithItsProcess() {
    let result = privacy(
        chromeWindows: [
            ScreenWindow(windowID: 3, processID: 12, title: "Docs (Incognito)"),
            ScreenWindow(windowID: 4, processID: 12, title: "Mail", frame: normalFrame),
        ],
        urls: [:],
        unreadable: [4]
    )

    #expect(
        result.browsers == [
            BrowserDoubts(
                processID: 12,
                bundleID: "com.google.Chrome",
                name: "Google Chrome",
                doubts: [.privateWindow(app: "Google Chrome"), .unreadWindow(app: "Google Chrome")]
            )
        ]
    )
    #expect(
        result.browsers.first?.situation
            == "has a private window and a window that could not be read"
    )
}

private let offSpace = ScreenWindow(
    windowID: 20,
    processID: 12,
    title: "Docs",
    frame: normalFrame,
    isOnScreen: false
)

private func remembered(
    _ memory: WindowRecords,
    _ window: ScreenWindow,
    read: [UInt32: String]
) -> AudioPrivacy {
    var exclusions = ExclusionList.defaults
    exclusions.hosts.append("bank.example.com")
    let fresh = BrowserWindowReads(
        addresses: read,
        unreadable: read[window.windowID] == nil ? [window.windowID] : [],
        accessibilityTitles: read[window.windowID] == nil
            ? [:] : [window.windowID: ["\(window.title) - Google Chrome"]]
    )
    return AudioPrivacySurvey.privacy(
        apps: apps,
        windows: [window],
        reads: memory.recall(fresh, windows: [window]),
        exclusions: exclusions
    )
}

@Test func aRememberedAddressIsTrustedWhileTheTitleIsTheSame() {
    let memory = WindowRecords()
    #expect(!remembered(memory, offSpace, read: [20: "https://docs.example.com"]).browserInDoubt)

    #expect(!remembered(memory, offSpace, read: [:]).browserInDoubt)
}

@Test func aChangedTitleMakesARememberedWindowUnreadForGood() {
    let memory = WindowRecords()
    _ = remembered(memory, offSpace, read: [20: "https://docs.example.com"])
    var renamed = offSpace
    renamed.title = "Inbox"

    #expect(remembered(memory, renamed, read: [:]).doubt == .unreadWindow(app: "Google Chrome"))
    #expect(remembered(memory, offSpace, read: [:]).browserInDoubt)
}

@Test func aPrivateTitleBeatsARememberedAddress() {
    let memory = WindowRecords()
    var privateWindow = offSpace
    privateWindow.title = "Docs (Incognito)"
    _ = remembered(memory, privateWindow, read: [20: "https://docs.example.com"])

    #expect(
        remembered(memory, privateWindow, read: [:]).doubt == .privateWindow(app: "Google Chrome")
    )
}

@Test func aRememberedAddressGoesThroughTheBlockedSiteCheck() {
    let memory = WindowRecords()
    _ = remembered(memory, offSpace, read: [20: "https://bank.example.com/home"])

    #expect(remembered(memory, offSpace, read: [:]).doubt == .blockedSite(app: "Google Chrome"))
}

@Test func aWindowThatLeavesTheListIsForgotten() {
    let memory = WindowRecords()
    _ = remembered(memory, offSpace, read: [20: "https://docs.example.com"])
    let other = ScreenWindow(windowID: 21, processID: 12, title: "Mail", frame: normalFrame)
    _ = remembered(memory, other, read: [21: "https://mail.example.com"])

    #expect(memory.count == 1)
    #expect(remembered(memory, offSpace, read: [:]).browserInDoubt)
}

@Test func aWindowNeverReadStaysUnread() {
    let memory = WindowRecords()

    #expect(remembered(memory, offSpace, read: [:]).doubt == .unreadWindow(app: "Google Chrome"))
}

@Test func anEmptyTitleIsNotEnoughToTrustARememberedAddress() {
    let memory = WindowRecords()
    var untitled = offSpace
    untitled.title = ""
    _ = remembered(memory, untitled, read: [20: "https://docs.example.com"])

    #expect(remembered(memory, untitled, read: [:]).browserInDoubt)
}

@Test func anOnScreenWindowThatCannotBeReadIsNotTrustedFromMemory() {
    let memory = WindowRecords()
    var onScreen = offSpace
    onScreen.isOnScreen = true
    _ = remembered(memory, onScreen, read: [20: "https://docs.example.com"])

    #expect(remembered(memory, onScreen, read: [:]).doubt == .unreadWindow(app: "Google Chrome"))
    #expect(remembered(memory, offSpace, read: [:]).doubt == .unreadWindow(app: "Google Chrome"))
}

@Test func aNeverBrowserNeedsAReadableTitleWhenPrivateWindowsAreExcluded() {
    let app = ScreenApp(processID: 30, bundleID: "com.example.reader", name: "Reader")
    let detection = BrowserDetection(neverBrowserBundleIDs: [app.bundleID])
    let window = ScreenWindow(windowID: 7, processID: 30, title: "Page", frame: normalFrame)
    func survey(_ titles: WindowTitleReads, exclusions: ExclusionList = .defaults) -> AudioPrivacy {
        AudioPrivacySurvey.privacy(
            apps: [app],
            windows: [window],
            reads: BrowserWindowReads(),
            exclusions: exclusions,
            titleReads: titles,
            detection: detection
        )
    }

    let unread = WindowTitleReads(unread: [7])
    #expect(survey(unread).doubts == [.unreadWindow(app: "Reader")])
    #expect(survey(WindowTitleReads(titles: [7: [""]])).doubts == [.unreadWindow(app: "Reader")])
    #expect(survey(WindowTitleReads(trusted: false)).doubts == [.noAccessibility])
    #expect(survey(WindowTitleReads(titles: [7: ["Page"]])).doubts.isEmpty)

    var excluded = ExclusionList.defaults
    excluded.bundleIDs.insert(app.bundleID)
    let result = survey(unread, exclusions: excluded)
    #expect(result.excludedBundleIDs.contains(app.bundleID))
    #expect(result.doubts.isEmpty)

    var recording = ExclusionList.defaults
    recording.recordsPrivateWindows = true
    #expect(survey(unread, exclusions: recording).doubts.isEmpty)
}

@Test func aNeverBrowserNeedsPrivacyProofForHiddenAudio() {
    let app = ScreenApp(processID: 30, bundleID: "com.example.reader", name: "Reader")
    let detection = BrowserDetection(neverBrowserBundleIDs: [app.bundleID])
    let window = ScreenWindow(
        windowID: 7,
        processID: 30,
        title: "Page",
        frame: normalFrame,
        isOnScreen: false
    )
    func survey(
        _ titles: WindowTitleReads,
        exclusions: ExclusionList = .defaults,
        detector: BrowserDetection
    ) -> AudioPrivacy {
        AudioPrivacySurvey.privacy(
            apps: [app],
            windows: [window],
            reads: BrowserWindowReads(),
            exclusions: exclusions,
            titleReads: titles,
            detection: detector
        )
    }

    let missing = WindowTitleReads()
    #expect(survey(missing, detector: detection).doubts == [.unreadWindow(app: "Reader")])
    let untrusted = WindowTitleReads(trusted: false)
    #expect(survey(untrusted, detector: detection).doubts == [.noAccessibility])
    let hidden = WindowTitleReads(titles: [7: ["Page - Incognito"]])
    #expect(survey(hidden, detector: detection).doubts == [.privateWindow(app: "Reader")])
    #expect(survey(missing, detector: BrowserDetection()).doubts.isEmpty)
    var excluded = ExclusionList.defaults
    excluded.bundleIDs.insert(app.bundleID)
    #expect(survey(missing, exclusions: excluded, detector: detection).doubts.isEmpty)
    var allowed = ExclusionList.defaults
    allowed.recordsPrivateWindows = true
    #expect(survey(missing, exclusions: allowed, detector: detection).doubts.isEmpty)
}

@Test func aNeverBrowserWithUnknownHiddenGeometryKeepsTheHoldUnlessAlreadyExcluded() {
    let app = ScreenApp(processID: 30, bundleID: "com.example.reader.helper", name: "Reader")
    let detection = BrowserDetection(neverBrowserBundleIDs: [app.bundleID])
    let window = ScreenWindow(windowID: 7, processID: 30, title: "", isOnScreen: false)
    func survey(_ exclusions: ExclusionList) -> AudioPrivacy {
        AudioPrivacySurvey.privacy(
            apps: [app],
            windows: [window],
            reads: BrowserWindowReads(),
            exclusions: exclusions,
            detection: detection
        )
    }

    #expect(survey(.defaults).doubts == [.unreadWindow(app: "Reader")])
    var blocked = ExclusionList.defaults
    blocked.bundleIDs.insert("COM.EXAMPLE.READER")
    #expect(survey(blocked).doubts.isEmpty)
    let watcher = LiveBrowserWatchHost(detection: detection, exclusions: blocked)
    #expect(!watcher.watches(bundleID: app.bundleID, bundleURL: nil))
}
