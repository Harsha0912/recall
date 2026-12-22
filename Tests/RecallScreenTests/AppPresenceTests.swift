import CoreGraphics
import Foundation
import RecallCore
import Testing

@testable import RecallScreen

private let display = CGRect(x: 0, y: 0, width: 640, height: 384)
private let start = ContinuousClock.now
private let recall = "org.example.recall"
private let notes = RunningApp(processID: 50, bundleID: "org.example.notes")
private let tool = RunningApp(processID: 60, bundleID: "org.example.tool")
private let vault = RunningApp(processID: 70, bundleID: "org.example.vault")
private let recallApp = RunningApp(processID: 99, bundleID: recall)
private let rules = ExclusionList(
    bundleIDs: ["org.example.vault"],
    hosts: ["blocked.example"],
    privateWindowMarkers: ["Private Browsing"]
)

private func at(_ seconds: Double) -> ContinuousClock.Instant {
    start + .milliseconds(Int(seconds * 1_000))
}

private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var time = start
    private var reading: AppPresence.Reading?

    init(_ apps: [RunningApp]) { reading = .init(apps: apps) }

    var now: ContinuousClock.Instant { lock.withLock { time } }
    var seen: AppPresence.Reading? { lock.withLock { reading } }
    func set(_ seconds: Double) { lock.withLock { time = at(seconds) } }
    func run(_ apps: [RunningApp]?, ownWindow: Bool = false) {
        lock.withLock { reading = apps.map { .init(apps: $0, ownWindowShown: ownWindow) } }
    }
}

private func presence(_ world: World, exclusions: ExclusionList = rules) -> AppPresence {
    AppPresence(
        exclusions: exclusions,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { $0(world.seen) },
        now: { world.now }
    )
}

private let notesWindow = ScreenWindow(
    windowID: 11,
    processID: notes.processID,
    title: "Groceries",
    frame: CGRect(x: 100, y: 100, width: 200, height: 150)
)

private func survey(
    _ presence: AppPresence,
    at seconds: Double,
    apps: [RunningApp] = [notes],
    windows: [ScreenWindow] = [notesWindow],
    excepted: Set<UInt32> = [],
    browser: Int32? = nil,
    reads: BrowserWindowReads = BrowserWindowReads(),
    titles: WindowTitleReads = WindowTitleReads()
) {
    let listed = apps.map {
        ScreenApp(
            processID: $0.processID,
            bundleID: $0.bundleID,
            kind: $0.processID == browser ? .browser : .other
        )
    }
    presence.surveyed(
        AppPresence.Survey(
            apps: listed,
            windows: windows,
            exceptedWindowIDs: excepted,
            browserReads: reads,
            titleReads: titles
        ),
        at: at(seconds)
    )
}

private func watch(
    _ presence: AppPresence,
    _ world: World,
    through end: Int,
    during change: (Int) -> Void = { _ in }
) {
    for second in 0...end {
        world.set(Double(second))
        change(second)
        presence.look()
        survey(presence, at: Double(second))
    }
}

@Test func everyRunningAppIsNamedEvenWithoutAWindow() {
    let world = World([notes, tool, recallApp])
    let presence = presence(world)
    watch(presence, world, through: 10)

    let named = presence.bundleIDs(from: at(8), through: at(9))
    #expect(named == [notes.bundleID, tool.bundleID])
}

@Test func anExcludedAppRunningAroundThePictureLeavesItWithoutAnAppList() {
    for (first, last) in [(0, 20), (9, 9), (4, 4), (10, 20)] {
        let world = World([notes])
        let presence = presence(world)
        watch(presence, world, through: 20) { second in
            world.run((first...last).contains(second) ? [notes, vault] : [notes])
        }
        #expect(presence.bundleIDs(from: at(8), through: at(9)) == nil)
    }
}

@Test func anAppListReturnsOnceTheExcludedAppHasBeenGoneForAWhile() {
    let world = World([notes])
    let presence = presence(world)
    watch(presence, world, through: 20) { world.run($0 < 3 ? [notes, vault] : [notes]) }

    #expect(presence.bundleIDs(from: at(7), through: at(7)) == nil)
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == [notes.bundleID])
}

@Test func anExcludedAppThatOnlyShowsUpInANoticeStillCounts() {
    let world = World([notes])
    let presence = presence(world)
    watch(presence, world, through: 10) { if $0 == 9 { presence.appChanged(vault) } }
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)

    let unknown = AppPresenceNotice()
    watch(unknown.presence, unknown.world, through: 10) {
        if $0 == 6 { unknown.presence.appChanged(nil) }
    }
    #expect(unknown.presence.bundleIDs(from: at(8), through: at(8)) == nil)
}

private struct AppPresenceNotice {
    let world = World([notes])
    let presence: AppPresence
    init() { presence = RecallScreenTests.presence(world) }
}

@Test func helpersOfAnExcludedAppCountToo() {
    let helper = RunningApp(processID: 71, bundleID: "org.example.vault.menu")
    let world = World([notes, helper])
    let presence = presence(world)
    watch(presence, world, through: 10)
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)
}

@Test func anAppThatQuitJustBeforeThePictureIsStillNamed() {
    let world = World([notes])
    let presence = presence(world)
    watch(presence, world, through: 12) { world.run($0 < 6 ? [notes, tool] : [notes]) }

    #expect(presence.bundleIDs(from: at(9), through: at(9)) == [notes.bundleID, tool.bundleID])
}

@Test func anUnknownListOfRunningAppsMeansNoAppList() {
    for failing in [2, 6, 9] {
        let world = World([notes])
        let presence = presence(world)
        watch(presence, world, through: 10) { world.run($0 == failing ? nil : [notes]) }
        #expect(presence.bundleIDs(from: at(7), through: at(8)) == nil)
    }
    let empty = World([])
    let blind = presence(empty)
    watch(blind, empty, through: 10)
    #expect(blind.bundleIDs(from: at(7), through: at(8)) == nil)
}

@Test func aPictureNeedsAnswersFromBeforeAndAfterIt() {
    let world = World([notes])
    let presence = presence(world)
    #expect(presence.bundleIDs(from: at(0), through: at(0)) == nil)
    watch(presence, world, through: 10)

    #expect(presence.bundleIDs(from: at(4), through: at(4)) == nil)
    #expect(presence.bundleIDs(from: at(5), through: at(5)) != nil)
    #expect(presence.bundleIDs(from: at(10), through: at(10)) != nil)
    #expect(presence.bundleIDs(from: at(10), through: at(10.5)) == nil)
}

@Test func aLongSilenceMeansNoAppList() {
    let world = World([notes])
    let presence = presence(world)
    for second in [0.0, 1, 9, 10] {
        world.set(second)
        presence.look()
        survey(presence, at: second)
    }
    #expect(presence.bundleIDs(from: at(9), through: at(9)) == nil)
}

private let web = RunningApp(processID: 42, bundleID: "org.example.web")

private func webWindow(_ title: String = "Plain page", shown: Bool = false) -> ScreenWindow {
    ScreenWindow(
        windowID: 12,
        processID: web.processID,
        title: title,
        frame: CGRect(x: 0, y: 0, width: 400, height: 300),
        isOnScreen: shown
    )
}

private func page(_ address: String?, titles: [String]?) -> BrowserWindowReads {
    var reads = BrowserWindowReads()
    reads.addresses[12] = address
    reads.accessibilityTitles[12] = titles
    if address == nil { reads.unreadable.insert(12) }
    return reads
}

private func named(
    exclusions: ExclusionList = rules,
    app: RunningApp = web,
    during survey: (AppPresence, Double) -> Void
) -> Set<String>? {
    let world = World([notes, app])
    let presence = presence(world, exclusions: exclusions)
    for second in 0...10 {
        world.set(Double(second))
        presence.look()
        survey(presence, Double(second))
    }
    return presence.bundleIDs(from: at(8), through: at(8))
}

@Test func aBrowserWindowOnAnAllowedPageKeepsTheAppListOnScreenOrNot() {
    for shown in [true, false] {
        let list = named { presence, second in
            survey(
                presence,
                at: second,
                apps: [notes, web],
                windows: [notesWindow, webWindow(shown: shown)],
                excepted: shown ? [] : [12],
                browser: web.processID,
                reads: page("https://allowed.example/", titles: ["Plain page - Web"])
            )
        }
        #expect(list == [notes.bundleID, web.bundleID])
    }
}

private func namedWithExtraWindow(
    _ title: String = "Window",
    size: CGSize,
    shown: Bool,
    change: (inout BrowserWindowReads) -> Void = { $0.unreadable.insert(14) }
) -> Set<String>? {
    var extra = webWindow(title, shown: shown)
    extra.windowID = 14
    extra.frame = CGRect(origin: .zero, size: size)
    var main = webWindow(shown: true)
    main.frame = CGRect(x: 0, y: 0, width: 1_200, height: 800)
    var reads = page("https://allowed.example/", titles: ["Plain page - Web"])
    change(&reads)
    return named { presence, second in
        survey(
            presence,
            at: second,
            apps: [notes, web],
            windows: [notesWindow, main, extra],
            excepted: [14],
            browser: web.processID,
            reads: reads
        )
    }
}

private let tiny = CGSize(width: 66, height: 20)
private let strip = CGSize(width: 1_200, height: 190)

@Test func onlyATinyUnreadBrowserHelperIsIgnored() {
    for shown in [true, false] {
        #expect(namedWithExtraWindow(size: tiny, shown: shown) != nil)
        #expect(namedWithExtraWindow(size: strip, shown: shown) == nil)
        #expect(namedWithExtraWindow("Private Browsing", size: tiny, shown: shown) == nil)
    }
}

@Test func aKnownUnsafePageCountsWhateverTheWindowsShape() {
    let changes: [(inout BrowserWindowReads) -> Void] = [
        { $0.addresses[14] = "https://blocked.example/" },
        { $0.internalPages.insert(14) },
        { $0.sourceViews[14] = "https://allowed.example/" },
    ]
    for size in [tiny, strip] {
        for shown in [true, false] {
            for change in changes {
                let list = namedWithExtraWindow(size: size, shown: shown) {
                    change(&$0)
                    $0.accessibilityTitles[14] = ["Window - Web"]
                }
                #expect(list == nil)
            }
        }
    }
}

@Test func aPrivateBlockedInternalOrUnreadBrowserWindowMeansNoAppList() {
    var recorded = rules
    recorded.recordsPrivateWindows = true
    var ownPage = page(nil, titles: ["Plain page - Web"])
    ownPage.unreadable = []
    ownPage.internalPages = [12]
    var source = page(nil, titles: ["Plain page - Web"])
    source.unreadable = []
    source.sourceViews[12] = "https://allowed.example/"
    let unsafe = [
        ownPage,
        source,
        page("https://allowed.example/", titles: ["Plain page - Web (Private Browsing)"]),
        page("https://blocked.example/", titles: ["Plain page - Web"]),
        page("https://allowed.example/", titles: nil),
        page(nil, titles: ["Plain page - Web"]),
        BrowserWindowReads(unreadable: [12], trusted: false),
    ]
    for exclusions in [rules, recorded] {
        for reads in unsafe {
            for shown in [true, false] {
                let list = named(exclusions: exclusions) { presence, second in
                    survey(
                        presence,
                        at: second,
                        apps: [notes, web],
                        windows: [notesWindow, webWindow(shown: shown)],
                        browser: web.processID,
                        reads: reads
                    )
                }
                #expect(list == nil)
            }
        }
    }
}

@Test func aBrowserThatIsAlwaysPrivateMeansNoAppList() {
    var recorded = rules
    recorded.recordsPrivateWindows = true
    let onion = RunningApp(processID: web.processID, bundleID: "org.torproject.torbrowser")
    let list = named(exclusions: recorded, app: onion) { presence, second in
        survey(
            presence,
            at: second,
            apps: [notes, onion],
            windows: [notesWindow, webWindow()],
            browser: web.processID,
            reads: page("https://allowed.example/", titles: ["Plain page"])
        )
    }
    #expect(list == nil)
}

@Test func aWindowSeenAsPrivateStaysUnsafeUntilItCloses() {
    var titles = WindowTitleReads()
    titles.titles[12] = ["Plain page (Private Browsing)"]
    func list(closing: Double) -> Set<String>? {
        named { presence, second in
            survey(
                presence,
                at: second,
                apps: [notes, web],
                windows: second < closing
                    ? [notesWindow, webWindow(shown: second < 2)] : [notesWindow],
                titles: second < 2 ? titles : WindowTitleReads()
            )
        }
    }
    #expect(list(closing: 20) == nil)
    #expect(list(closing: 5) == nil)
    #expect(list(closing: 3) == [notes.bundleID, web.bundleID])
}

@Test func aWindowLeftOutOfTheVideoMeansNoAppList() {
    let list = named { presence, second in
        survey(
            presence,
            at: second,
            apps: [notes, web],
            windows: [notesWindow, webWindow(shown: true)],
            excepted: second == 5 ? [12] : []
        )
    }
    #expect(list == nil)
}

@Test func anExcludedAppOrAnotherRecallInTheListingMeansNoAppList() {
    let otherRecall = RunningApp(processID: web.processID, bundleID: recall)
    let excluded = RunningApp(processID: web.processID, bundleID: vault.bundleID)
    for app in [otherRecall, excluded] {
        let list = named { presence, second in
            survey(
                presence,
                at: second,
                apps: second == 5 ? [notes, app] : [notes],
                windows: second == 5 ? [notesWindow, webWindow()] : [notesWindow]
            )
        }
        #expect(list == nil)
    }
}

@Test func failedOrMissingSurveysMeanNoAppList() {
    let failed = named { presence, second in
        if second == 6 {
            presence.surveyFailed(at: at(second))
        } else {
            survey(presence, at: second)
        }
    }
    #expect(failed == nil)
    let missing = named { presence, second in
        if second < 2 || second > 8 { survey(presence, at: second) }
    }
    #expect(missing == nil)
}

@Test func newsAboutOneAppNeverStandsInForTheWholeList() {
    let world = World([notes])
    let answers = Answers()
    let late = AppPresence(
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { answers.hold($0) },
        now: { world.now }
    )
    for second in 0...8 {
        world.set(Double(second))
        late.look()
        if second < 8 { answers.give(.init(apps: [notes])) }
        survey(late, at: Double(second))
    }
    late.appChanged(tool)
    #expect(late.bundleIDs(from: at(8), through: at(8)) == nil)
    answers.give(.init(apps: [notes]))
    #expect(late.bundleIDs(from: at(8), through: at(8)) == [notes.bundleID, tool.bundleID])
}

private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable (AppPresence.Reading?) -> Void] = []
    func hold(_ done: @escaping @Sendable (AppPresence.Reading?) -> Void) {
        lock.withLock { waiting.append(done) }
    }
    func give(_ reading: AppPresence.Reading) {
        let ready = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        for done in ready { done(reading) }
    }
}

@Test func aSurveyReportsWhatItSawToTheRunningAppHistory() {
    let world = World([notes])
    let presence = presence(world)
    var checked = CaptureSurvey(
        exclusions: rules,
        recordingEvidence: true,
        ownProcessID: recallApp.processID,
        processBundleID: recall
    )
    checked.presence = presence
    let excluded = ScreenApp(processID: vault.processID, bundleID: vault.bundleID)
    for second in 0...20 {
        world.set(Double(second))
        presence.look()
        _ = checked.plan(
            apps: second == 12 ? [excluded] : [],
            windows: [],
            listedAt: at(Double(second))
        )
    }
    #expect(presence.bundleIDs(from: at(11), through: at(11)) == nil)
    #expect(presence.bundleIDs(from: at(18), through: at(18)) == [notes.bundleID])
}

@Test func recallItselfIsAllowedOnlyWhileNoneOfItsWindowsIsShown() {
    let world = World([notes, recallApp])
    let presence = presence(world)
    watch(presence, world, through: 20) {
        world.run([notes, recallApp], ownWindow: $0 == 12)
    }
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)

    let quiet = World([notes, recallApp])
    let calm = RecallScreenTests.presence(quiet)
    watch(calm, quiet, through: 20)
    #expect(calm.bundleIDs(from: at(8), through: at(8)) == [notes.bundleID])
}

private func shared(
    _ world: World,
    during change: (Int) -> Void = { _ in }
) async -> [VisibleApps?] {
    let guarded = presence(world)
    let listed = OnScreenWindow(
        windowID: notesWindow.windowID,
        processID: notes.processID,
        title: notesWindow.title,
        frame: notesWindow.frame
    )
    let flow = FrameFlow(
        maxFramesPerSecond: 1,
        displays: 1,
        exclusions: rules,
        ledger: FrameLedger(),
        presence: guarded,
        listWindows: { [listed] },
        now: { world.now }
    )
    let plan = CaptureFilterPlan.make(
        apps: [ScreenApp(processID: notes.processID, bundleID: notes.bundleID)],
        windows: [notesWindow],
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        recordingEvidence: true
    )
    world.set(0)
    guarded.look()
    survey(guarded, at: 0)
    await flow.started(plan: plan, displays: [1])
    var out: [VisibleApps?] = []
    for second in 1...14 {
        world.set(Double(second))
        change(second)
        var frame = squareFrame(x: second * 20, at: Double(second))
        frame.heldAt = at(Double(second))
        _ = flow.arrived(frame, onDisplayAt: display)
        survey(guarded, at: Double(second))
        out += await flow.surveyed(startedAt: at(Double(second)), plan: plan, displays: [1]) { _ in
            true
        }.released.map(\.shareApps)
    }
    return out
}

@Test func savedPicturesNameWindowlessAppsSoLaterRulesCanFindThem() async throws {
    let lists = await shared(World([notes, tool, recallApp]))

    try #require(lists.count == 14)
    #expect(lists.prefix(4).allSatisfy { $0 == nil })
    for list in lists.dropFirst(4) {
        #expect(list?.bundleIDs == [notes.bundleID, tool.bundleID])
    }
}

@Test func savedPicturesLoseTheirAppListWhileAnExcludedAppRuns() async throws {
    let world = World([notes])
    let lists = await shared(world) { world.run($0 == 7 ? [notes, vault] : [notes]) }

    try #require(lists.count == 14)
    #expect(lists[4] != nil && lists[5] != nil)
    #expect(lists[6...11].allSatisfy { $0 == nil })
    #expect(lists[12] != nil)
}
