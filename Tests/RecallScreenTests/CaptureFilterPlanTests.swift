import CoreGraphics
import RecallCore
import Testing

@testable import RecallScreen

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
        ownProcessID: 13,
        browserURLs: [102: "https://github.com/Harsha0912/recall", 103: "https://example.com"]
    )
    #expect(plan.exceptedWindowIDs == [103])
    #expect(plan.clearedBrowserWindows == [102: "Recall - GitHub"])
}

/// A browser window stays in the video only when its address was read and
/// the site is allowed, whether or not it is the front window.
@Test func browserWindowsStayOnlyWithAnAllowedAddress() {
    var exclusions = ExclusionList.defaults
    exclusions.hosts.append("127.0.0.1")
    let chrome = [
        ScreenWindow(windowID: 200, processID: 12, title: "Docs"),
        ScreenWindow(windowID: 201, processID: 12, title: "Local page"),
        ScreenWindow(windowID: 202, processID: 12, title: "Settings"),
        ScreenWindow(windowID: 203, processID: 12, title: "Docs", isOnScreen: false),
    ]
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: chrome,
        exclusions: exclusions,
        ownProcessID: 13,
        browserURLs: [
            200: "https://docs.example.com",
            201: "http://127.0.0.1:8765/magenta.html",
            // 202: no address could be read.
            203: "https://docs.example.com",
        ]
    )
    #expect(plan.includedProcessIDs.contains(12))
    #expect(plan.exceptedWindowIDs == [201, 202])
    #expect(plan.clearedBrowserWindows == [200: "Docs", 203: "Docs"])
    #expect(plan.browserProcessIDs == [12])
}

@Test func aBrowserWindowWithNoMatchingReadIsLeftOutOfTheVideo() {
    let otherSpace = ScreenWindow(
        windowID: 204,
        processID: 12,
        title: "Docs",
        frame: CGRect(x: 0, y: 0, width: 800, height: 600),
        isOnScreen: false
    )
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: [otherSpace],
        exclusions: .defaults,
        ownProcessID: 13,
        browserURLs: [:]
    )
    #expect(plan.includedProcessIDs.contains(12))
    #expect(plan.exceptedWindowIDs == [204])
    #expect(plan.clearedBrowserWindows.isEmpty)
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
