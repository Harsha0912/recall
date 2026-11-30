import RecallCore
import Testing

@testable import RecallScreen

private let apps = [
    ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
    ScreenApp(processID: 12, bundleID: "com.google.Chrome"),
]

private func privacy(chromeWindows: [ScreenWindow], urls: [UInt32: String]) -> AudioPrivacy {
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("com.example.Telehealth")
    let windows = [ScreenWindow(windowID: 1, processID: 10, title: "Groceries")] + chromeWindows
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: exclusions,
        ownProcessID: 99,
        browserURLs: urls
    )
    return AudioPrivacySurvey.privacy(plan: plan, windows: windows, exclusions: exclusions)
}

/// System audio cannot leave out one browser window, or even one browser
/// (its sound comes from helper processes), so any browser window the video
/// leaves out puts the browser in doubt, and system audio hears nothing.
@Test func aBrowserWindowTheVideoLeavesOutPutsSystemAudioInDoubt() {
    let incognito = privacy(
        chromeWindows: [
            ScreenWindow(windowID: 2, processID: 12, title: "Docs"),
            ScreenWindow(windowID: 3, processID: 12, title: "New Incognito Tab"),
        ],
        urls: [2: "https://docs.example.com", 3: "https://example.com"]
    )
    #expect(incognito.browserInDoubt)
    #expect(incognito.excludedBundleIDs.contains("com.example.Telehealth"))

    let unreadable = privacy(
        chromeWindows: [ScreenWindow(windowID: 2, processID: 12, title: "Docs")],
        urls: [:]
    )
    #expect(unreadable.browserInDoubt)

    let clear = privacy(
        chromeWindows: [ScreenWindow(windowID: 2, processID: 12, title: "Docs")],
        urls: [2: "https://docs.example.com"]
    )
    #expect(!clear.browserInDoubt)
}
