import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

private func exclusions(recording: Bool) -> ExclusionList {
    var list = ExclusionList.defaults
    list.recordsPrivateWindows = recording
    list.bundleIDs.insert("com.example.Telehealth")
    list.hosts.append("bank.example.com")
    return list
}

private let chrome = "com.google.Chrome"
private let incognitoTitle = "Recipes - Google Chrome (Incognito)"

@Test(arguments: [false, true])
func screenTextFromAPrivateWindowIsKeptOnlyWhenTheSettingIsOn(recording: Bool) {
    let reason = ScreenPrivacy.reason(
        bundleID: chrome,
        windowTitle: incognitoTitle,
        url: "https://recipes.example.com",
        exclusions: exclusions(recording: recording),
        isBrowser: true
    )
    #expect(reason == (recording ? nil : .privateWindow))
}

@Test(arguments: [false, true])
func screenTextFromABlockedSiteOrExcludedAppIsNeverKept(recording: Bool) {
    let list = exclusions(recording: recording)
    let blocked = ScreenPrivacy.reason(
        bundleID: chrome,
        windowTitle: recording ? incognitoTitle : "Account - Google Chrome",
        url: "https://bank.example.com/home",
        exclusions: list,
        isBrowser: true
    )
    #expect(blocked == .blockedHost("bank.example.com"))
    let excluded = ScreenPrivacy.reason(
        bundleID: "com.example.Telehealth",
        windowTitle: "Visit",
        url: nil,
        exclusions: list,
        isBrowser: false
    )
    #expect(excluded == .blockedApp(bundleID: "com.example.Telehealth"))
    let noAddress = ScreenPrivacy.reason(
        bundleID: chrome,
        windowTitle: "Docs",
        url: nil,
        exclusions: list,
        isBrowser: true
    )
    #expect(noAddress == .browserURLUnavailable)
}

@Test(arguments: [false, true])
func torBrowserIsRecordedOnlyWhenTheSettingIsOn(recording: Bool) {
    let reason = ScreenPrivacy.reason(
        bundleID: "org.torproject.torbrowser",
        windowTitle: "News",
        url: "https://news.example.com",
        exclusions: exclusions(recording: recording),
        isBrowser: true
    )
    #expect(reason == (recording ? nil : .privateWindow))
}

private let videoApps = [
    ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
    ScreenApp(processID: 12, bundleID: chrome, name: "Google Chrome"),
    ScreenApp(processID: 15, bundleID: "com.example.Telehealth"),
]

private let videoWindows = [
    ScreenWindow(windowID: 100, processID: 10, title: "Journal (Private)"),
    ScreenWindow(windowID: 102, processID: 12, title: "Recall - GitHub"),
    ScreenWindow(windowID: 103, processID: 12, title: "Recipes"),
    ScreenWindow(windowID: 104, processID: 12, title: "Account"),
    ScreenWindow(windowID: 105, processID: 12, title: "Untitled"),
    ScreenWindow(windowID: 106, processID: 15, title: "Visit"),
]

private func videoPlan(recording: Bool) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: videoApps,
        windows: videoWindows,
        exclusions: exclusions(recording: recording),
        ownProcessID: 99,
        browserReads: BrowserWindowReads(
            addresses: [
                102: "https://github.com/Harsha0912/recall",
                103: "https://recipes.example.com",
                104: "https://bank.example.com/home",
            ],
            unreadable: [105],
            accessibilityTitles: [
                102: ["Recall - GitHub - Google Chrome"],
                103: [incognitoTitle],
                104: ["Account - Google Chrome (Incognito)"],
            ]
        ),
        titleReads: WindowTitleReads(titles: [100: ["Journal (Private)"]])
    )
}

@Test func withTheSettingOffPrivateWindowsStayOutOfTheVideo() {
    let plan = videoPlan(recording: false)

    #expect(plan.exceptedWindowIDs == [100, 103, 104, 105])
    #expect(plan.clearedBrowserWindows == [102: "Recall - GitHub"])
    #expect(plan.titleCheckedProcessIDs == [10])
    #expect(!plan.includedProcessIDs.contains(15))
}

@Test func withTheSettingOnPrivateWindowsAreInTheVideoButBlockedSitesAndExcludedAppsAreNot() {
    let plan = videoPlan(recording: true)

    #expect(plan.exceptedWindowIDs == [104, 105])
    #expect(plan.clearedBrowserWindows == [102: "Recall - GitHub", 103: "Recipes"])
    #expect(plan.titleCheckedProcessIDs.isEmpty)
    #expect(!plan.includedProcessIDs.contains(15))
    #expect(plan.videoDoubts.contains(.blockedSite(app: "Google Chrome")))
}

@Test func withTheSettingOnABrowserWindowWithAnAddressButNoTitleIsCleared() {
    let window = ScreenWindow(windowID: 7, processID: 12, title: "Docs")
    let reads = BrowserWindowReads(addresses: [7: "https://docs.example.com"])

    let off = BrowserVideoRead(
        window: window,
        app: videoApps[1],
        reads: reads,
        exclusions: exclusions(recording: false)
    )
    let on = BrowserVideoRead(
        window: window,
        app: videoApps[1],
        reads: reads,
        exclusions: exclusions(recording: true)
    )

    #expect(off == .leftOut(.unreadWindow(app: "Google Chrome")))
    #expect(on == .cleared)
}

@Test(arguments: [false, true])
func otherAppsHaveTheirTitlesReadOnlyWhenPrivateWindowsAreLeftOut(recording: Bool) {
    let survey = CaptureSurvey(exclusions: exclusions(recording: recording), ownProcessID: 99)

    #expect(survey.titledProcessIDs(apps: videoApps) == (recording ? [] : [10]))
}

private func audioDoubts(
    recording: Bool,
    windows: [ScreenWindow],
    urls: [UInt32: String] = [:],
    titles: [UInt32: [String]] = [:],
    unreadable: Set<UInt32> = [],
    trusted: Bool = true,
    bundleID: String = chrome
) -> [AudioDoubt] {
    AudioPrivacySurvey.privacy(
        apps: [ScreenApp(processID: 12, bundleID: bundleID, name: "Browser", kind: .browser)],
        windows: windows,
        reads: BrowserWindowReads(
            addresses: urls,
            unreadable: unreadable,
            trusted: trusted,
            accessibilityTitles: titles
        ),
        exclusions: exclusions(recording: recording)
    ).doubts
}

@Test(arguments: [false, true])
func aPrivateWindowSilencesSystemAudioOnlyWhenTheSettingIsOff(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "Recipes")],
        urls: [3: "https://recipes.example.com"],
        titles: [3: [incognitoTitle]]
    )
    #expect(doubts == (recording ? [] : [.privateWindow(app: "Browser")]))
}

@Test(arguments: [false, true])
func anUnreadWindowOnAnotherSpaceSilencesSystemAudioOnlyWhenTheSettingIsOff(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "Docs", isOnScreen: false)],
        unreadable: [3]
    )
    #expect(doubts == (recording ? [] : [.unreadWindow(app: "Browser")]))
}

@Test(arguments: [false, true])
func anUnreadWindowOnScreenSilencesSystemAudioInBothModes(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "Docs")],
        unreadable: [3]
    )
    #expect(doubts == [.unreadWindow(app: "Browser")])
}

@Test(arguments: [false, true])
func aBlockedSiteSilencesSystemAudioInBothModes(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "Account", isOnScreen: false)],
        urls: [3: "https://bank.example.com/home"],
        titles: [3: ["Account - Google Chrome (Incognito)"]]
    )
    #expect(doubts == [.blockedSite(app: "Browser")])
}

@Test(arguments: [false, true])
func missingAccessibilitySilencesSystemAudioInBothModes(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "Docs", isOnScreen: false)],
        unreadable: [3],
        trusted: false
    )
    #expect(doubts == [.noAccessibility])
}

@Test(arguments: [false, true])
func torBrowserSilencesSystemAudioOnlyWhenTheSettingIsOff(recording: Bool) {
    let doubts = audioDoubts(
        recording: recording,
        windows: [ScreenWindow(windowID: 3, processID: 12, title: "News")],
        urls: [3: "https://news.example.com"],
        titles: [3: ["News - Tor Browser"]],
        bundleID: "org.torproject.torbrowser"
    )
    #expect(doubts == (recording ? [] : [.privateWindow(app: "Browser")]))
}
