import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private struct Shown: WindowAddressSource {
    var frame: CGRect?
    var title: String?
    var shows: BrowserPage
    func address() -> String? { shows.address }
    func page() -> BrowserPage { shows }
}

private let chrome = ScreenApp(processID: 12, bundleID: "com.google.Chrome", name: "Google Chrome")
private let tor = ScreenApp(processID: 14, bundleID: "org.torproject.torbrowser", name: "Tor")
private let excludedBrowser = ScreenApp(
    processID: 16,
    bundleID: "com.example.Excluded",
    name: "Excluded",
    kind: .browser
)

private func place(_ slot: Int) -> CGRect {
    CGRect(x: slot * 40, y: slot * 30, width: 800, height: 600)
}

private func exclusions(recording: Bool = false) -> ExclusionList {
    var list = ExclusionList.defaults
    list.recordsPrivateWindows = recording
    list.hosts.append("bank.example.com")
    list.bundleIDs.insert("com.example.Excluded")
    return list
}

private func window(_ id: UInt32, _ title: String, app: ScreenApp = chrome, onScreen: Bool = true)
    -> ScreenWindow
{
    ScreenWindow(
        windowID: id,
        processID: app.processID,
        title: title,
        frame: place(Int(id)),
        isOnScreen: onScreen
    )
}

private func shown(_ id: UInt32, _ title: String, _ page: BrowserPage) -> Shown {
    Shown(frame: place(Int(id)), title: title, shows: page)
}

private func surveyed(
    _ windows: [ScreenWindow],
    candidates: [Int32: [Shown]],
    apps: [ScreenApp] = [chrome],
    exclusions list: ExclusionList = exclusions(),
    inTime: Bool = true
) -> BrowserWindowReads {
    WindowRecords().browserReads(
        windows: windows,
        browserPIDs: Set(apps.filter(\.isBrowser).map(\.processID)),
        inTime: { inTime },
        candidates: { candidates[$0] ?? [] }
    )
}

private func planned(
    _ windows: [ScreenWindow],
    reads: BrowserWindowReads,
    apps: [ScreenApp] = [chrome],
    exclusions list: ExclusionList = exclusions(),
    unreadAddress: UnreadAddressPolicy
) -> CaptureFilterPlan {
    CaptureFilterPlan.make(
        apps: apps,
        windows: windows,
        exclusions: list,
        ownProcessID: 1,
        browserReads: reads,
        unreadAddress: unreadAddress
    )
}

private let docs = window(1, "Docs")
private let docsUnread = [chrome.processID: [shown(1, "Docs - Google Chrome", .unread)]]
private let docsRead = [
    chrome.processID: [shown(1, "Docs - Google Chrome", .address("https://docs.example.com"))]
]

@Test(arguments: [false, true])
func aBrowserWindowWhoseOnlyUnknownIsItsAddressIsKeptLocallyOnlyInTheTrial(recording: Bool) {
    let list = exclusions(recording: recording)
    let reads = surveyed([docs], candidates: docsUnread, exclusions: list)
    let legacy = planned([docs], reads: reads, exclusions: list, unreadAddress: .leaveOut)
    let trial = planned([docs], reads: reads, exclusions: list, unreadAddress: .keepLocalOnly)

    #expect(reads.unreadAddressTitles == [1: "Docs - Google Chrome"])
    #expect(legacy.exceptedWindowIDs == [1])
    #expect(legacy.localOnlyBrowserWindows.isEmpty)
    #expect(legacy.videoDoubts == [.unreadWindow(app: "Google Chrome")])
    #expect(trial.exceptedWindowIDs.isEmpty)
    #expect(trial.localOnlyBrowserWindows == [1: "Docs"])
    #expect(trial.clearedBrowserWindows.isEmpty)
    #expect(trial.videoDoubts.isEmpty)
    #expect(trial.includedProcessIDs.contains(chrome.processID))
}

@Test(arguments: [false, true])
func everyKnownExclusionStillWinsInTheTrial(recording: Bool) {
    let list = exclusions(recording: recording)
    let apps = [chrome, tor, excludedBrowser]
    let windows = [
        docs,
        window(2, "Account"),
        window(3, "Source"),
        window(4, "Settings"),
        window(5, "Recipes"),
        window(6, "Elsewhere", onScreen: false),
        window(7, "Statement"),
        window(8, "Inbox"),
        window(9, "News", app: tor),
        window(10, "Visit", app: excludedBrowser),
    ]
    let candidates: [Int32: [Shown]] = [
        chrome.processID: [
            shown(1, "Docs - Google Chrome", .unread),
            shown(2, "Account - Google Chrome", .address("https://bank.example.com/home")),
            shown(3, "Source - Google Chrome", .sourceView("https://bank.example.com/")),
            shown(4, "Settings - Google Chrome", .internalPage),
            shown(5, "Recipes - Google Chrome (Incognito)", .unread),
            shown(6, "Elsewhere - Google Chrome", .unread),
            shown(7, "Statement - Google Chrome", .address("https://bank.example.com/s")),
            shown(7, "Statement - Google Chrome", .unread),
            shown(8, "Something else", .unread),
        ],
        tor.processID: [shown(9, "News - Tor", .unread)],
        excludedBrowser.processID: [shown(10, "Visit - Excluded", .unread)],
    ]
    let reads = surveyed(windows, candidates: candidates, apps: apps, exclusions: list)
    let plan = planned(
        windows,
        reads: reads,
        apps: apps,
        exclusions: list,
        unreadAddress: .keepLocalOnly
    )

    let kept: [UInt32: String] =
        recording ? [1: "Docs", 5: "Recipes", 9: "News"] : [1: "Docs"]
    #expect(plan.localOnlyBrowserWindows == kept)
    #expect(plan.exceptedWindowIDs == Set(1...9).subtracting(kept.keys))
    #expect(!plan.includedProcessIDs.contains(excludedBrowser.processID))
    #expect(plan.videoDoubts.contains(.blockedSite(app: "Google Chrome")))
    #expect(reads.unreadAddressTitles[7] == nil)
    #expect(reads.unreadAddressTitles[8] == nil)
}

@Test(arguments: [false, true])
func aWindowWithoutPositiveEvidenceStaysOutInTheTrial(recording: Bool) {
    let list = exclusions(recording: recording)
    let untrusted = BrowserWindowAddresses.untrusted([docs])
    let late = surveyed([docs], candidates: docsUnread, exclusions: list, inTime: false)
    let unlisted = surveyed([docs], candidates: [:], exclusions: list)
    let untitled = window(11, "")
    let blank = surveyed(
        [untitled],
        candidates: [chrome.processID: [shown(11, "", .unread)]],
        exclusions: list
    )

    for (windows, reads) in [([docs], untrusted), ([docs], late), ([docs], unlisted)] {
        let plan = planned(windows, reads: reads, exclusions: list, unreadAddress: .keepLocalOnly)
        #expect(plan.localOnlyBrowserWindows.isEmpty)
        #expect(plan.exceptedWindowIDs == [1])
    }
    let plan = planned([untitled], reads: blank, exclusions: list, unreadAddress: .keepLocalOnly)
    #expect(plan.localOnlyBrowserWindows.isEmpty)
    #expect(plan.exceptedWindowIDs == [11])
}

@Test func theEvidenceChangesNothingWithoutTheTrial() {
    let windows = [docs, window(2, "Account"), window(5, "Recipes")]
    let candidates: [Int32: [Shown]] = [
        chrome.processID: [
            shown(1, "Docs - Google Chrome", .unread),
            shown(2, "Account - Google Chrome", .address("https://bank.example.com/home")),
            shown(5, "Recipes - Google Chrome (Incognito)", .unread),
        ]
    ]
    for recording in [false, true] {
        let list = exclusions(recording: recording)
        let reads = surveyed(windows, candidates: candidates, exclusions: list)
        var bare = reads
        bare.unreadAddressTitles = [:]
        #expect(!reads.unreadAddressTitles.isEmpty)
        #expect(
            planned(windows, reads: reads, exclusions: list, unreadAddress: .leaveOut)
                == planned(windows, reads: bare, exclusions: list, unreadAddress: .leaveOut)
        )
        #expect(
            planned(windows, reads: reads, exclusions: list, unreadAddress: .leaveOut)
                == CaptureFilterPlan.make(
                    apps: [chrome],
                    windows: windows,
                    exclusions: list,
                    ownProcessID: 1,
                    browserReads: bare
                )
        )
    }
}

@Test func losingAnAddressTightensTheStreamAndRegainingItDoesNot() {
    let read = surveyed([docs], candidates: docsRead)
    let unread = surveyed([docs], candidates: docsUnread)
    let cleared = planned([docs], reads: read, unreadAddress: .keepLocalOnly)
    let local = planned([docs], reads: unread, unreadAddress: .keepLocalOnly)
    let legacy = planned([docs], reads: unread, unreadAddress: .leaveOut)

    #expect(cleared.clearedBrowserWindows == [1: "Docs"])
    #expect(local.streamChange(from: cleared) == .tightens)
    #expect(legacy.streamChange(from: cleared) == .tightens)
    #expect(cleared.streamChange(from: local) == .none)
    #expect(local.streamChange(from: local) == .none)
}

@Test func aRedirectToABlockedAddressTightensTheStream() {
    let local = planned(
        [docs],
        reads: surveyed([docs], candidates: docsUnread),
        unreadAddress: .keepLocalOnly
    )
    let blocked = planned(
        [docs],
        reads: surveyed(
            [docs],
            candidates: [
                chrome.processID: [
                    shown(1, "Docs - Google Chrome", .address("https://bank.example.com/x"))
                ]
            ]
        ),
        unreadAddress: .keepLocalOnly
    )

    #expect(blocked.exceptedWindowIDs == [1])
    #expect(blocked.localOnlyBrowserWindows.isEmpty)
    #expect(blocked.streamChange(from: local) == .tightens)
}

@Test func aWindowArrivingFromAnotherSpaceWidensAndANewOneTightens() {
    let away = window(1, "Docs", onScreen: false)
    let hidden = planned(
        [away],
        reads: surveyed([away], candidates: docsUnread),
        unreadAddress: .keepLocalOnly
    )
    let local = planned(
        [docs],
        reads: surveyed([docs], candidates: docsUnread),
        unreadAddress: .keepLocalOnly
    )
    let none = planned([], reads: BrowserWindowReads(), unreadAddress: .keepLocalOnly)

    #expect(hidden.exceptedWindowIDs == [1])
    #expect(hidden.localOnlyBrowserWindows.isEmpty)
    #expect(local.streamChange(from: hidden) == .widens)
    #expect(local.streamChange(from: none) == .tightens)
}

@Test func aRenamedLocalOnlyWindowNeedsNoNewFilter() {
    let renamed = window(1, "Docs 2")
    let before = planned(
        [docs],
        reads: surveyed([docs], candidates: docsUnread),
        unreadAddress: .keepLocalOnly
    )
    let after = planned(
        [renamed],
        reads: surveyed(
            [renamed],
            candidates: [chrome.processID: [shown(1, "Docs 2 - Google Chrome", .unread)]]
        ),
        unreadAddress: .keepLocalOnly
    )

    #expect(after.localOnlyBrowserWindows == [1: "Docs 2"])
    #expect(after.streamChange(from: before) == .none)
}

private struct TempBundle {
    let url: URL

    init(files: [String]) throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "recall-trial-\(UUID().uuidString)")
            .appending(path: "Shell.app")
        let contents = url.appending(path: "Contents")
        for file in files {
            let path = contents.appending(path: file)
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: path)
        }
        let plist: [String: Any] = ["CFBundleName": "Shell"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

@Test func anAppNewlyDetectedAsABrowserTightensAndIsKeptLocallyOnlyWhenItsAddressIsUnread()
    throws
{
    let plain = try TempBundle(files: ["MacOS/Shell"])
    defer { plain.remove() }
    let fork = try TempBundle(
        files: ["Frameworks/Shell Framework.framework/Resources/chrome_100_percent.pak"]
    )
    defer { fork.remove() }
    let bundleID = "com.example.shell"
    let before = ScreenApp(
        processID: 30,
        bundleID: bundleID,
        name: "Shell",
        kind: BrowserDetection(locate: { _ in plain.url }).kind(processID: 30, bundleID: bundleID)
    )
    let after = ScreenApp(
        processID: 31,
        bundleID: bundleID,
        name: "Shell",
        kind: BrowserDetection(locate: { _ in fork.url }).kind(processID: 31, bundleID: bundleID)
    )
    #expect(before.kind == .other)
    #expect(after.kind == .browser)

    let board = { (app: ScreenApp) in
        ScreenWindow(windowID: 20, processID: app.processID, title: "Board", frame: place(20))
    }
    let shownBoard = [Shown(frame: place(20), title: "Board - Shell", shows: .unread)]
    let earlier = CaptureFilterPlan.make(
        apps: [before],
        windows: [board(before)],
        exclusions: exclusions(),
        ownProcessID: 1,
        titleReads: WindowTitleReads(titles: [20: ["Board - Shell"]]),
        unreadAddress: .keepLocalOnly
    )
    let reads = surveyed(
        [board(after)],
        candidates: [after.processID: shownBoard],
        apps: [after]
    )
    let later = planned([board(after)], reads: reads, apps: [after], unreadAddress: .keepLocalOnly)
    let legacy = planned([board(after)], reads: reads, apps: [after], unreadAddress: .leaveOut)

    #expect(earlier.clearedWindows == [20: "Board"])
    #expect(later.localOnlyBrowserWindows == [20: "Board"])
    #expect(later.streamChange(from: earlier) == .tightens)
    #expect(legacy.exceptedWindowIDs == [20])
    #expect(legacy.streamChange(from: earlier) == .tightens)
}

private let front = CGRect(x: 0, y: 0, width: 1_200, height: 800)
private let browser = FrontApp(
    processID: 40,
    bundleID: "com.google.Chrome",
    name: "Chrome",
    isBrowser: true
)
private let torFront = FrontApp(
    processID: 41,
    bundleID: "org.torproject.torbrowser",
    name: "Tor",
    isBrowser: true
)

private func frontVerdict(
    _ title: String,
    read: FrontWindowRead?,
    app: FrontApp = browser,
    recording: Bool = false,
    filter: FilterInEffect? = nil,
    arrived: FrontWindowStamp? = nil,
    unreadAddress: UnreadAddressPolicy
) -> FrontWindowVerdict {
    let shownWindow = OnScreenWindow(
        windowID: 70,
        processID: app.processID,
        title: title,
        frame: front
    )
    return FrontWindowJudge.verdict(
        windows: [shownWindow],
        ownProcessID: 1,
        filter: filter,
        exclusions: exclusions(recording: recording),
        unreadAddress: unreadAddress,
        app: { $0 == app.processID ? app : nil },
        read: { _, _ in read },
        arrived: arrived
    )
}

@Test func theFrontWindowWithAnUnreadAddressIsKeptLocallyOnlyInTheTrial() {
    let read = FrontWindowRead(title: "Docs - Chrome", page: .unread)
    let unread = FrontWindowBlock(reason: .browserURLUnavailable, app: "Chrome")

    #expect(frontVerdict("Docs", read: read, unreadAddress: .leaveOut) == .excluded(unread))
    #expect(
        frontVerdict("Docs", read: read, unreadAddress: .keepLocalOnly)
            == .localOnly(windowID: 70, app: "Chrome")
    )
    #expect(
        frontVerdict("Docs", read: read, unreadAddress: .keepLocalOnly).visibility
            == .localOnly(windowIDs: [70])
    )
    #expect(
        frontVerdict("Docs", read: read, unreadAddress: .keepLocalOnly).failSafeBlock == unread
    )
}

@Test func theFrontWindowIsExcludedInTheTrialWhenAnythingButTheAddressIsInDoubt() {
    let unread = { (app: String?) in
        FrontWindowVerdict.excluded(FrontWindowBlock(reason: .browserURLUnavailable, app: app))
    }
    let trial = UnreadAddressPolicy.keepLocalOnly
    let docs = FrontWindowRead(title: "Docs - Chrome", page: .unread)

    #expect(frontVerdict("Docs", read: nil, unreadAddress: trial) == unread("Chrome"))
    #expect(
        frontVerdict(
            "Docs",
            read: FrontWindowRead(title: "Mail - Chrome", page: .unread),
            unreadAddress: trial
        )
            == unread("Chrome")
    )
    #expect(
        frontVerdict("", read: FrontWindowRead(title: "", page: .unread), unreadAddress: trial)
            == unread("Chrome")
    )
    #expect(
        frontVerdict(
            "Docs",
            read: FrontWindowRead(
                title: "Docs - Chrome",
                page: .address("https://bank.example.com/a")
            ),
            unreadAddress: trial
        ) == .excluded(FrontWindowBlock(reason: .blockedHost("bank.example.com"), app: "Chrome"))
    )
    for page in [
        BrowserPage.internalPage, .sourceView("https://bank.example.com/"),
        .sourceView("https://docs.example.com/"),
    ] {
        #expect(
            frontVerdict(
                "Docs",
                read: FrontWindowRead(title: "Docs - Chrome", page: page),
                unreadAddress: trial
            ) == unread("Chrome")
        )
    }
    #expect(
        frontVerdict(
            "Docs",
            read: FrontWindowRead(title: "Docs - Chrome (Incognito)", page: .unread),
            unreadAddress: trial
        ) == .excluded(FrontWindowBlock(reason: .privateWindow, app: "Chrome"))
    )
    #expect(
        frontVerdict(
            "News",
            read: FrontWindowRead(title: "News - Tor", page: .unread),
            app: torFront,
            unreadAddress: trial
        ) == unread("Tor")
    )
    #expect(
        frontVerdict(
            "News",
            read: FrontWindowRead(title: "News - Tor", page: .unread),
            app: torFront,
            recording: true,
            unreadAddress: trial
        ) == .localOnly(windowID: 70, app: "Tor")
    )
    #expect(
        frontVerdict(
            "Docs",
            read: docs,
            arrived: FrontWindowStamp(
                OnScreenWindow(
                    windowID: 71,
                    processID: browser.processID,
                    title: "Docs",
                    frame: front
                ),
                ordinary: []
            ),
            unreadAddress: trial
        ) == .excluded(FrontWindowBlock(reason: .frontWindowChanged, app: "Chrome"))
    )
    #expect(
        frontVerdict(
            "Docs",
            read: docs,
            filter: FilterInEffect(includedProcessIDs: [40], exceptedWindowIDs: [70]),
            unreadAddress: trial
        ) == .eligible
    )
    #expect(
        frontVerdict(
            "Docs",
            read: FrontWindowRead(
                title: "Docs - Chrome",
                page: .address("https://docs.example.com")
            ),
            unreadAddress: trial
        ) == .eligible
    )
}

@Test func theLegacyFrontBlockIsUnchanged() {
    let cases: [(FrontWindowRead?, ExclusionReason?)] = [
        (nil, .browserURLUnavailable),
        (FrontWindowRead(title: "Docs - Chrome", page: .unread), .browserURLUnavailable),
        (FrontWindowRead(title: "Docs - Chrome", page: nil), .browserURLUnavailable),
        (FrontWindowRead(title: "Docs - Chrome", page: .internalPage), .browserURLUnavailable),
        (FrontWindowRead(title: "Docs - Chrome", page: .address("https://docs.example.com")), nil),
        (
            FrontWindowRead(title: "Docs - Chrome", page: .address("https://bank.example.com/a")),
            .blockedHost("bank.example.com")
        ),
        (FrontWindowRead(title: "Docs - Chrome (Incognito)", page: .unread), .privateWindow),
    ]
    for (read, reason) in cases {
        let shownWindow = OnScreenWindow(windowID: 70, processID: 40, title: "Docs", frame: front)
        let block = FrontWindowJudge.block(
            windows: [shownWindow],
            ownProcessID: 1,
            filter: nil,
            exclusions: exclusions(),
            app: { $0 == 40 ? browser : nil },
            read: { _, _ in read }
        )
        #expect(block == reason.map { FrontWindowBlock(reason: $0, app: "Chrome") })
    }
}
