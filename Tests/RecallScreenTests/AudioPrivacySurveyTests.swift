import RecallCore
import Testing

@testable import RecallScreen

/// System audio cannot leave out one window, so a browser is silenced whole
/// while any of its windows is one the video leaves out.
@Test func aBrowserWithAWindowTheVideoLeavesOutIsSilenced() {
    let apps = [
        ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
        ScreenApp(processID: 12, bundleID: "com.google.Chrome"),
        ScreenApp(processID: 15, bundleID: "com.apple.Safari"),
        ScreenApp(processID: 16, bundleID: "com.example.Telehealth"),
    ]
    let windows = [
        ScreenWindow(windowID: 1, processID: 10, title: "Groceries"),
        ScreenWindow(windowID: 2, processID: 12, title: "Docs"),
        ScreenWindow(windowID: 3, processID: 12, title: "New Incognito Tab"),
        ScreenWindow(windowID: 4, processID: 15, title: "Docs"),
    ]
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("com.example.Telehealth")
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: exclusions,
        ownProcessID: 99,
        browserURLs: [2: "https://docs.example.com", 3: "https://example.com", 4: "https://a.org"]
    )

    let silenced = AudioPrivacySurvey.silenced(
        plan: plan,
        windows: windows,
        bundleIDs: Dictionary(uniqueKeysWithValues: apps.map { ($0.processID, $0.bundleID) }),
        exclusions: exclusions
    )

    #expect(silenced.contains("com.google.Chrome"))
    #expect(silenced.contains("com.example.Telehealth"))
    #expect(!silenced.contains("com.apple.Safari"))
    #expect(!silenced.contains("com.apple.Notes"))
}
