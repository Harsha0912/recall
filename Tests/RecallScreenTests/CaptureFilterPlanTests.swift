import RecallCore
import RecallScreen
import Testing

private let apps = [
    ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
    ScreenApp(processID: 11, bundleID: "com.1password.1password"),
    ScreenApp(processID: 12, bundleID: "com.google.Chrome"),
    ScreenApp(processID: 13, bundleID: "io.github.harsha0912.recall"),
    ScreenApp(processID: 14, bundleID: ""),
]

private let windows = [
    ScreenWindow(windowID: 100, processID: 10, title: "Groceries"),
    ScreenWindow(windowID: 101, processID: 11, title: "1Password"),
    ScreenWindow(windowID: 102, processID: 12, title: "Recall - GitHub"),
    ScreenWindow(windowID: 103, processID: 12, title: "New Incognito Tab"),
]

@Test func excludedAppsAndRecallItselfAreNotIncluded() {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 13
    )
    // A system process with no bundle ID still shows, such as the menu bar.
    #expect(plan.includedProcessIDs == [10, 12, 14])
}

@Test func privateWindowsOfIncludedAppsAreLeftOut() {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 13
    )
    #expect(plan.exceptedWindowIDs == [103])
}

@Test func userExclusionsFromConfigAreLeftOutToo() {
    var exclusions = ExclusionList.defaults
    exclusions.bundleIDs.insert("COM.APPLE.NOTES")
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: exclusions,
        ownProcessID: 13
    )
    #expect(!plan.includedProcessIDs.contains(10))
    // Windows of an app that is already left out need no exception.
    #expect(!plan.exceptedWindowIDs.contains(100))
}

@Test func theBrowserRuleFailsClosed() {
    let exclusions = ExclusionList.defaults
    #expect(
        ScreenPrivacy.reason(
            bundleID: "com.google.Chrome",
            windowTitle: "Docs",
            url: nil,
            exclusions: exclusions
        ) == .browserURLUnavailable
    )
    #expect(
        ScreenPrivacy.reason(
            bundleID: "com.google.Chrome",
            windowTitle: "Docs",
            url: "https://docs.example.com",
            exclusions: exclusions
        ) == nil
    )
    #expect(
        ScreenPrivacy.reason(
            bundleID: "com.apple.Notes",
            windowTitle: "Groceries",
            url: nil,
            exclusions: exclusions
        ) == nil
    )
    #expect(
        ScreenPrivacy.reason(
            bundleID: "com.google.Chrome",
            windowTitle: "Bank",
            url: "https://www.chase.com/login",
            exclusions: exclusions
        ) == .blockedHost("chase.com")
    )
}
