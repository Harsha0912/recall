import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct FakeBundle {
    let url: URL

    init(name: String, files: [String], webSchemes: [String] = []) throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "recall-bundles-\(UUID().uuidString)")
            .appending(path: "\(name).app")
        let contents = url.appending(path: "Contents")
        for file in files {
            let path = contents.appending(path: file)
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: path)
        }
        let plist: [String: Any] = [
            "CFBundleURLTypes": webSchemes.isEmpty ? [] : [["CFBundleURLSchemes": webSchemes]]
        ]
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private let forkFiles = ["Frameworks/Fork Framework.framework/Resources/chrome_100_percent.pak"]
private let versionedForkFiles = [
    "Frameworks/Fork Framework.framework/Versions/Current/Resources/chrome_100_percent.pak"
]
private let electronFiles = [
    "Frameworks/Electron Framework.framework/Resources/chrome_100_percent.pak",
    "Resources/app.asar",
]
private let renamedElectronFiles = [
    "Frameworks/Chatty Framework.framework/Resources/chrome_100_percent.pak",
    "Resources/app.asar",
]

@Test func anUnlistedChromiumForkIsABrowser() throws {
    for files in [forkFiles, versionedForkFiles] {
        let fork = try FakeBundle(name: "Fork", files: files)
        defer { fork.remove() }
        #expect(BundleInspection.engine(ofBundleAt: fork.url) == .chromiumBrowser)
        #expect(BrowserDetection().isBrowser(bundleID: "com.example.fork", bundleURL: fork.url))
    }
}

@Test func anUnlistedGeckoBrowserIsABrowser() throws {
    let gecko = try FakeBundle(name: "Lizard", files: ["MacOS/XUL"])
    defer { gecko.remove() }
    #expect(
        BrowserDetection().kind(bundleID: "com.example.lizard", bundleURL: gecko.url) == .browser
    )
    #expect(
        BrowserDetection().kind(bundleID: "org.mozilla.thunderbird", bundleURL: gecko.url) == .other
    )
}

@Test func anAppThatOpensWebAddressesIsABrowser() throws {
    let webkit = try FakeBundle(name: "Pane", files: ["MacOS/Pane"], webSchemes: ["HTTPS"])
    defer { webkit.remove() }
    #expect(BundleInspection.engine(ofBundleAt: webkit.url) == .webHandler)
    #expect(BrowserDetection().isBrowser(bundleID: "com.example.pane", bundleURL: webkit.url))
}

@Test func electronAppsEmbedChromiumButAreNotBrowsersEvenWhenTheyOpenWebAddresses() throws {
    for files in [electronFiles, renamedElectronFiles] {
        let chat = try FakeBundle(name: "Chat", files: files, webSchemes: ["http", "https"])
        defer { chat.remove() }
        #expect(
            BrowserDetection().kind(bundleID: "com.example.chat", bundleURL: chat.url)
                == .embedsChromium
        )
    }
}

@Test func aPlainAppIsNotABrowser() throws {
    let notes = try FakeBundle(name: "Notes", files: ["MacOS/Notes"], webSchemes: ["notes"])
    defer { notes.remove() }
    #expect(BrowserDetection().kind(bundleID: "com.example.notes", bundleURL: notes.url) == .other)
    #expect(BrowserDetection().kind(bundleID: "com.example.notes", bundleURL: nil) == .other)
}

@Test func listedAndAlwaysPrivateBrowsersNeedNoBundle() {
    let detection = BrowserDetection(inspect: { _ in .other }, locate: { _ in nil })
    for id in [
        "ai.perplexity.comet", "com.openai.atlas", "org.chromium.Thorium", "net.imput.helium",
        "ru.yandex.desktop.yandex-browser", "com.sigmaos.sigmaos.macos",
        "net.mullvad.mullvadbrowser",
    ] {
        #expect(detection.kind(processID: 5, bundleID: id) == .browser)
    }
    #expect(ScreenPrivacy.isAlwaysPrivate(bundleID: "net.mullvad.mullvadbrowser"))
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

@Test func theBundleIsInspectedOncePerBundleIDAndPath() {
    let inspections = Counter()
    let lookups = Counter()
    let detection = BrowserDetection(
        inspect: { _ in
            inspections.add()
            return .chromiumBrowser
        },
        locate: { _ in
            lookups.add()
            return URL(filePath: "/Applications/Fork.app")
        }
    )
    for _ in 0..<5 {
        #expect(detection.kind(processID: 40, bundleID: "com.example.fork") == .browser)
    }
    #expect(detection.kind(processID: 41, bundleID: "com.example.fork") == .browser)
    #expect(inspections.count == 1)
    #expect(lookups.count == 2)
}

@Test func anUpdatedBundleAtTheSamePathIsInspectedAgain() throws {
    let bundle = try FakeBundle(name: "Fork", files: forkFiles)
    defer { bundle.remove() }
    let inspections = Counter()
    let detection = BrowserDetection(inspect: { url in
        inspections.add()
        return BundleInspection.engine(ofBundleAt: url)
    })
    #expect(detection.kind(bundleID: "com.example.fork", bundleURL: bundle.url) == .browser)
    #expect(detection.kind(bundleID: "com.example.fork", bundleURL: bundle.url) == .browser)
    #expect(inspections.count == 1)
    try FileManager.default.removeItem(at: bundle.url.appending(path: "Contents/Frameworks"))
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: 60)],
        ofItemAtPath: bundle.url.appending(path: "Contents/Info.plist").path
    )
    #expect(detection.kind(bundleID: "com.example.fork", bundleURL: bundle.url) == .other)
    #expect(inspections.count == 2)
}

@Test func aRunningAppKeepsItsKindWithoutRereadingItsBundle() throws {
    let bundle = try FakeBundle(name: "Fork", files: forkFiles)
    defer { bundle.remove() }
    let detection = BrowserDetection(locate: { _ in bundle.url })
    #expect(detection.kind(processID: 50, bundleID: "com.example.fork") == .browser)
    try FileManager.default.removeItem(at: bundle.url)
    #expect(detection.kind(processID: 50, bundleID: "com.example.fork") == .browser)
    #expect(detection.kind(processID: 51, bundleID: "com.example.fork") == .other)
}

@Test func theWindowWatcherCoversADetectedBrowserButNotAnElectronApp() throws {
    let fork = try FakeBundle(name: "Fork", files: forkFiles)
    let chat = try FakeBundle(name: "Chat", files: electronFiles)
    defer {
        fork.remove()
        chat.remove()
    }
    let host = LiveBrowserWatchHost(detection: BrowserDetection())
    #expect(host.watches(bundleID: "com.example.fork", bundleURL: fork.url))
    #expect(!host.watches(bundleID: "com.example.chat", bundleURL: chat.url))
    #expect(host.watches(bundleID: "net.mullvad.mullvadbrowser", bundleURL: nil))
}

private let front = CGRect(x: 0, y: 0, width: 1_000, height: 700)
private let corner = CGRect(x: 1_100, y: 700, width: 900, height: 400)

private struct AXWindow: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var url: String?
    func address() -> String? { url }
}

private func plan(
    apps: [ScreenApp],
    windows: [ScreenWindow],
    browserCandidates: [AXWindow] = [],
    titles: [Int32: [WindowTitle]?] = [:]
) -> CaptureFilterPlan {
    let browsers = Set(apps.filter(\.isBrowser).map(\.processID))
    let reads = BrowserWindowAddresses.reads(
        windows: windows.filter { browsers.contains($0.processID) },
        inTime: { true },
        candidates: { _ in browserCandidates }
    )
    let titleReads = WindowRecords().titleReads(
        windows: windows,
        processIDs: Set(apps.filter { !$0.isBrowser }.map(\.processID)),
        inTime: { true },
        candidates: { titles[$0] ?? nil }
    )
    return CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: .defaults,
        ownProcessID: 1,
        browserReads: reads,
        titleReads: titleReads
    )
}

@Test func anUnlistedChromiumForksPrivateWindowMarkedOnlyInItsAccessibilityTitleIsLeftOut()
    throws
{
    let bundle = try FakeBundle(name: "Fork", files: forkFiles)
    defer { bundle.remove() }
    let detection = BrowserDetection(locate: { _ in bundle.url })
    let fork = ScreenApp(
        processID: 30,
        bundleID: "com.example.fork",
        name: "Fork",
        kind: detection.kind(processID: 30, bundleID: "com.example.fork")
    )
    let windows = [
        ScreenWindow(windowID: 1, processID: 30, title: "Team notes", frame: front),
        ScreenWindow(windowID: 2, processID: 30, title: "Plain page", frame: corner),
    ]
    let result = plan(
        apps: [fork],
        windows: windows,
        browserCandidates: [
            AXWindow(frame: front, title: "Team notes - Fork", url: "https://docs.example.com"),
            AXWindow(
                frame: corner,
                title: "Plain page - Fork (Incognito)",
                url: "http://plain.example.com/"
            ),
        ]
    )
    #expect(result.browserProcessIDs == [30])
    #expect(result.exceptedWindowIDs == [2])
    #expect(result.clearedBrowserWindows == [1: "Team notes"])
}

@Test func anUnknownAppWithAPrivateMarkedAccessibilityTitleIsLeftOut() {
    let pane = ScreenApp(processID: 31, bundleID: "com.example.pane", name: "Pane", kind: .other)
    let windows = [
        ScreenWindow(windowID: 3, processID: 31, title: "Plain page", frame: corner),
        ScreenWindow(windowID: 4, processID: 31, title: "Reading", frame: front),
    ]
    let result = plan(
        apps: [pane],
        windows: windows,
        titles: [
            31: [
                WindowTitle(frame: corner, title: "Plain page - Private Browsing"),
                WindowTitle(frame: front, title: "Reading"),
            ]
        ]
    )
    #expect(result.exceptedWindowIDs == [3])
    #expect(result.videoDoubts == [.privateWindow(app: "Pane")])
}

@Test func anUnpairedPrivateAccessibilityWindowLeavesOutEveryNormalWindowOfThatApp() {
    let pane = ScreenApp(processID: 31, bundleID: "com.example.pane", name: "Pane", kind: .other)
    let windows = [
        ScreenWindow(windowID: 3, processID: 31, title: "", frame: corner),
        ScreenWindow(windowID: 4, processID: 31, title: "Reading", frame: front),
        ScreenWindow(
            windowID: 5,
            processID: 31,
            title: "",
            frame: CGRect(x: 0, y: 0, width: 20, height: 20),
            layer: 25
        ),
    ]
    let result = plan(
        apps: [pane],
        windows: windows,
        titles: [
            31: [
                WindowTitle(frame: nil, title: "Secret - InPrivate"),
                WindowTitle(frame: front, title: "Reading"),
            ]
        ]
    )
    #expect(result.exceptedWindowIDs == [3, 4])
}

@Test func anElectronAppAndAnOrdinaryAppAreLeftOutOnlyWhileTheirTitleIsUnread() {
    let chat = ScreenApp(
        processID: 32,
        bundleID: "com.example.chat",
        name: "Chat",
        kind: .embedsChromium
    )
    let notes = ScreenApp(processID: 33, bundleID: "com.example.notes", name: "Notes", kind: .other)
    let windows = [
        ScreenWindow(windowID: 6, processID: 32, title: "General", frame: front),
        ScreenWindow(windowID: 7, processID: 33, title: "List", frame: corner),
    ]
    let read = plan(
        apps: [chat, notes],
        windows: windows,
        titles: [
            32: [WindowTitle(frame: front, title: "General")],
            33: [WindowTitle(frame: corner, title: "List")],
        ]
    )
    #expect(read.exceptedWindowIDs.isEmpty)
    #expect(read.browserProcessIDs.isEmpty)
    #expect(read.includedProcessIDs == [32, 33])
    #expect(read.clearedWindows == [6: "General", 7: "List"])
    let unread = plan(apps: [chat, notes], windows: windows)
    #expect(unread.exceptedWindowIDs == [6, 7])
    #expect(unread.videoDoubts == [.unreadWindow(app: "Chat"), .unreadWindow(app: "Notes")])
}

@Test func anUnreadWindowOfAnOrdinaryAppIsHeldOutUntilReadThenTrustedUntilItsTitleChanges() {
    let notes = ScreenApp(processID: 33, bundleID: "com.example.notes", name: "Notes", kind: .other)
    let menu = ScreenWindow(
        windowID: 8,
        processID: 33,
        title: "",
        frame: CGRect(x: 0, y: 0, width: 40, height: 20),
        layer: 101
    )
    var list = ScreenWindow(windowID: 7, processID: 33, title: "List", frame: corner)
    let records = WindowRecords()
    func survey(_ found: [WindowTitle]?) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: [notes],
            windows: [list, menu],
            exclusions: .defaults,
            ownProcessID: 1,
            titleReads: records.titleReads(
                windows: [list, menu],
                processIDs: [33],
                inTime: { true },
                candidates: { _ in found }
            )
        )
    }
    let unread = survey(nil)
    #expect(unread.exceptedWindowIDs == [7])
    #expect(unread.videoDoubts == [.unreadWindow(app: "Notes")])
    #expect(unread.titleCheckedProcessIDs == [33])
    let read = survey([WindowTitle(frame: corner, title: "List")])
    #expect(read.exceptedWindowIDs.isEmpty)
    #expect(read.clearedWindows == [7: "List"])
    #expect(survey(nil) == read)
    list.title = "Payroll"
    #expect(survey(nil).exceptedWindowIDs == [7])
}

@Test func titleReadsStopAtTheDeadlineAndSkipWindowsThatAreNotNormal() {
    let windows = [
        ScreenWindow(windowID: 8, processID: 34, title: "One", frame: front),
        ScreenWindow(windowID: 9, processID: 35, title: "Two", frame: corner),
        ScreenWindow(windowID: 10, processID: 34, title: "Off", frame: front, isOnScreen: false),
    ]
    let asked = Counter()
    let reads = WindowRecords().titleReads(
        windows: windows,
        processIDs: [34, 35],
        inTime: { asked.count == 0 },
        candidates: { _ in
            asked.add()
            return [WindowTitle(frame: front, title: "One")]
        }
    )
    #expect(reads.titles == [8: ["One"]])
    #expect(reads.unread == [9])
    #expect(asked.count == 1)
}
