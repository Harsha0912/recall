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
    #expect(plan.includedProcessIDs == [10, 12, 14])
}

@Test func privateWindowsOfIncludedAppsAreLeftOut() {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 13,
        browserReads: BrowserWindowReads(
            addresses: [102: "https://github.com/Harsha0912/recall", 103: "https://example.com"],
            accessibilityTitles: [
                102: ["Recall - GitHub - Google Chrome"],
                103: ["New Incognito Tab - Google Chrome (Incognito)"],
            ]
        )
    )
    #expect(plan.exceptedWindowIDs == [103])
    #expect(plan.clearedBrowserWindows == [102: "Recall - GitHub"])
}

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
        browserReads: BrowserWindowReads(
            addresses: [
                200: "https://docs.example.com",
                201: "http://127.0.0.1:8765/magenta.html",
                203: "https://docs.example.com",
            ],
            accessibilityTitles: [
                200: ["Docs - Google Chrome"],
                201: ["Local page - Google Chrome"],
                202: ["Settings - Google Chrome"],
                203: ["Docs - Google Chrome"],
            ]
        )
    )
    #expect(plan.includedProcessIDs.contains(12))
    #expect(plan.exceptedWindowIDs == [201, 202, 203])
    #expect(plan.clearedBrowserWindows == [200: "Docs"])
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
        browserReads: BrowserWindowReads()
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

@Test func everyProcessWithRecallsOwnBundleIDIsLeftOut() {
    let recall = "io.github.harsha0912.recall"
    let plan = CaptureFilterPlan.make(
        apps: apps + [ScreenApp(processID: 15, bundleID: recall)],
        windows: windows + [ScreenWindow(windowID: 104, processID: 15, title: "Recall")],
        exclusions: .defaults,
        ownProcessID: 13,
        ownBundleID: recall
    )
    #expect(plan.includedProcessIDs == [10, 12, 14])
    #expect(plan.leftOutProcessIDs == [11, 13, 15])
    #expect(plan.exceptedWindowIDs.isDisjoint(with: [101, 104]))
}

@Test func onlyTheOwnProcessIsLeftOutWithoutABundleID() {
    let plan = CaptureFilterPlan.make(
        apps: apps + [ScreenApp(processID: 15, bundleID: "io.github.harsha0912.recall")],
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 13,
        ownBundleID: nil
    )
    #expect(plan.includedProcessIDs == [10, 12, 14, 15])
}

@Test(arguments: [nil, ""] as [String?])
func unbundledRecorderLeavesRecallWindowsOut(bundleID: String?) {
    let survey = CaptureSurvey(exclusions: .defaults, ownProcessID: 14, processBundleID: bundleID)
    let running =
        apps + [
            ScreenApp(processID: 15, bundleID: "io.github.Harsha0912.Recall"),
            ScreenApp(processID: 16, bundleID: "io.github.harsha0912.recallnotes"),
        ]
    let plan = CaptureFilterPlan.make(
        apps: running,
        windows: windows + [
            ScreenWindow(windowID: 104, processID: 13, title: "Quick Search"),
            ScreenWindow(windowID: 105, processID: 15, title: ""),
            ScreenWindow(windowID: 106, processID: 15, title: "Timeline"),
            ScreenWindow(windowID: 107, processID: 16, title: "Quick Search"),
        ],
        exclusions: survey.exclusions,
        ownProcessID: survey.ownProcessID,
        ownBundleID: survey.ownBundleID
    )
    #expect(plan.includedProcessIDs == [10, 12, 16])
    #expect(plan.leftOutProcessIDs == [11, 13, 14, 15])
    #expect(survey.titledProcessIDs(apps: running) == [10, 16])
}

@Test func everyInstanceOfAnExcludedAppIsLeftOut() {
    let plan = CaptureFilterPlan.make(
        apps: apps + [ScreenApp(processID: 21, bundleID: "com.1Password.1password")],
        windows: [
            ScreenWindow(windowID: 110, processID: 11, title: "Vault"),
            ScreenWindow(windowID: 111, processID: 21, title: "Vault"),
        ],
        exclusions: .defaults,
        ownProcessID: 13
    )
    #expect(plan.leftOutProcessIDs == [11, 13, 21])
    #expect(plan.exceptedWindowIDs.isDisjoint(with: [110, 111]))
}

@Test func helpersOfAnExcludedAppAreLeftOutByBundlePrefixOrParent() {
    let helpers = [
        ScreenApp(processID: 30, bundleID: "com.1password.1password.helper"),
        ScreenApp(processID: 31, bundleID: "com.example.vault-support", parentProcessID: 11),
        ScreenApp(processID: 32, bundleID: "", parentProcessID: 31),
        ScreenApp(processID: 33, bundleID: "com.1password.1passwordish"),
        ScreenApp(processID: 34, bundleID: "com.example.notes-helper", parentProcessID: 10),
    ]
    let plan = CaptureFilterPlan.make(
        apps: apps + helpers,
        windows: [
            ScreenWindow(windowID: 120, processID: 31, title: "Unlock"),
            ScreenWindow(windowID: 121, processID: 33, title: "Other"),
        ],
        exclusions: .defaults,
        ownProcessID: 13
    )
    #expect(plan.leftOutProcessIDs == [11, 13, 30, 31, 32])
    #expect(plan.includedProcessIDs == [10, 12, 14, 33, 34])
    #expect(plan.exceptedWindowIDs.isDisjoint(with: [120]))
}

@Test func aWindowWithNoOwnerOrAnUnlistedOwnerIsLeftOutByItsApp() {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: [
            ScreenWindow(windowID: 130, processID: ScreenWindow.noOwner, title: ""),
            ScreenWindow(windowID: 131, processID: 99, title: "Running but not listed"),
        ],
        exclusions: .defaults,
        ownProcessID: 13
    )
    #expect(!plan.includedProcessIDs.contains(99))
    #expect(!plan.includedProcessIDs.contains(ScreenWindow.noOwner))
    #expect(plan.exceptedWindowIDs.isDisjoint(with: [130, 131]))
}

@Test func windowsLeftOutByTheirAppAreNotListedAsExceptions() {
    let plan = CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 13,
        ownBundleID: "io.github.harsha0912.recall"
    )
    #expect(plan.exceptedWindowIDs.isDisjoint(with: [101]))
}

@Test func aPasswordPromptAndItsHelperAreLeftOutOfTheVideoWithAnEmptyList() {
    let prompt = [
        ScreenApp(processID: 10, bundleID: "com.apple.Notes"),
        ScreenApp(processID: 20, bundleID: "com.apple.SecurityAgent"),
        ScreenApp(processID: 21, bundleID: "com.apple.helper", parentProcessID: 20),
    ]
    let plan = CaptureFilterPlan.make(
        apps: prompt,
        windows: [],
        exclusions: ExclusionList(bundleIDs: [], hosts: [], privateWindowMarkers: []),
        ownProcessID: 13
    )
    #expect(plan.includedProcessIDs == [10])
}
