import AppKit
import CoreGraphics
import CoreVideo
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
private let panelApp = RunningApp(processID: 80, bundleID: "com.apple.notificationcenterui")
private let panelWindow = OnScreenWindow(
    windowID: 15,
    processID: panelApp.processID,
    title: "",
    frame: display,
    layer: 21
)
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
    func show(_ reading: AppPresence.Reading) { lock.withLock { self.reading = reading } }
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

@Test func extraBrowserWindowsAreJudged() {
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

private func lateAnswer(
    _ reading: AppPresence.Reading?,
    at arrival: Double = 10,
    noticeAt notice: Double? = nil
) -> AppPresence {
    let world = World([notes])
    let answers = Answers()
    let presence = AppPresence(
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { answers.hold($0) },
        now: { world.now }
    )
    for second in 0...8 {
        world.set(Double(second))
        presence.look()
        if second < 8 { answers.give(.init(apps: [notes])) }
        survey(presence, at: Double(second))
    }
    let first = answers.take()
    if let notice {
        world.set(notice)
        presence.appChanged(tool)
    }
    world.set(arrival)
    for done in first { done(reading) }
    survey(presence, at: arrival)
    return presence
}

@Test func anAnswerCoversOnlyPicturesFromBeforeItWasAskedFor() {
    for notice in [nil, 8.1] {
        let presence = lateAnswer(.init(apps: [notes]), at: 8.2, noticeAt: notice)
        #expect(presence.bundleIDs(from: at(8), through: at(8)) != nil)
        #expect(presence.bundleIDs(from: at(8.1), through: at(8.1)) == nil)
    }
}

@Test func aSlowAnswerIsUnknownEvenWhenItLooksSafe() {
    for arrival in [8.3, 9, 10] {
        let presence = lateAnswer(.init(apps: [notes]), at: arrival)
        for time in [6.0, 7, 8, 9] {
            #expect(presence.bundleIDs(from: at(time), through: at(time)) == nil)
        }
    }
}

@Test func aLateUnsafeOrFailedAnswerRemovesEarlierAppLists() {
    for reading in [AppPresence.Reading(apps: [notes, vault]), nil] {
        let presence = lateAnswer(reading)
        #expect(presence.bundleIDs(from: at(7), through: at(7)) == nil)
        #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)
    }
}

@Test func aLateUnsafeAnswerAlsoCountsWhenItArrives() {
    let world = World([notes])
    let answers = Answers()
    let presence = AppPresence(
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { answers.hold($0) },
        now: { world.now }
    )
    for second in 0...20 where !(10...12).contains(second) {
        world.set(Double(second))
        presence.look()
        survey(presence, at: Double(second))
        if second == 8 { continue }
        if second == 9 {
            let waiting = answers.take()
            world.set(12)
            for done in waiting { done(.init(apps: [notes, vault])) }
            survey(presence, at: 12)
            continue
        }
        answers.give(.init(apps: [notes]))
    }
    #expect(presence.bundleIDs(from: at(16), through: at(16)) == nil)
    #expect(presence.bundleIDs(from: at(18), through: at(18)) == [notes.bundleID])
}

private func stalled(
    unsafe: AppPresence.Reading,
    from began: Double,
    until ended: Double
) -> AppPresence {
    let world = World([notes])
    let answers = Answers()
    let presence = AppPresence(
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { answers.hold($0) },
        now: { world.now }
    )
    for second in 0...30 {
        let time = Double(second)
        world.set(time)
        presence.look()
        survey(presence, at: time)
        guard time <= began || time >= ended else { continue }
        for done in answers.take() { done(time <= began ? unsafe : .init(apps: [notes])) }
    }
    return presence
}

@Test func answersThatAllArriveTogetherCannotVouchForTheTimeBeforeThem() {
    let readings = [
        AppPresence.Reading(apps: [notes, recallApp], ownWindowShown: true),
        AppPresence.Reading(apps: [notes, vault]),
    ]
    for reading in readings {
        for ended in [12.0, 14, 18] {
            let presence = stalled(unsafe: reading, from: 10, until: ended)
            for time in stride(from: 10.0, through: ended + 4.5, by: 0.5) {
                #expect(presence.bundleIDs(from: at(time), through: at(time)) == nil)
            }
            let later = at(ended + 5)
            #expect(presence.bundleIDs(from: later, through: later) == [notes.bundleID])
        }
    }
}

private func answeredLate(by delay: Double) -> [Double: Bool] {
    let world = World([notes])
    let answers = Answers()
    let presence = AppPresence(
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        read: { answers.hold($0) },
        now: { world.now }
    )
    var known: [Double: Bool] = [:]
    for second in 0...40 {
        let time = Double(second)
        world.set(time)
        presence.look()
        survey(presence, at: time)
        world.set(time + delay)
        let isUnsafe = (10...12).contains(second) || second >= 30
        answers.give(.init(apps: isUnsafe ? [notes, vault] : [notes]))
        known[time] = presence.bundleIDs(from: at(time), through: at(time)) != nil
        known[time + 0.2] = presence.bundleIDs(from: at(time + 0.2), through: at(time + 0.2)) != nil
    }
    return known
}

@Test func answersInARowCountOnlyForTheTimeTheyProve() {
    let prompt = answeredLate(by: 0.2)
    let slow = answeredLate(by: 0.3)
    for second in 0...40 {
        let time = Double(second)
        #expect(prompt[time] == ((6...9).contains(second) || (19...29).contains(second)))
        #expect(prompt[time + 0.2] == false)
        #expect(slow[time] == false)
    }
}

@Test func timeWithoutProofIsUnknownHoweverSafeTheAnswersAroundItAre() {
    for losses in [[10], [10, 11], [10, 14]] {
        let world = World([notes])
        let presence = presence(world)
        watch(presence, world, through: 30) { if losses.contains($0) { presence.lostTrack() } }
        let last = Double(losses.last ?? 0)
        for time in stride(from: 5.0, to: last + 5, by: 0.5) {
            #expect(presence.bundleIDs(from: at(time), through: at(time)) == nil)
        }
        #expect(presence.bundleIDs(from: at(last + 5), through: at(last + 5)) == [notes.bundleID])
    }
}

@Test func aLongTurnOfTheMainThreadIsAStall() {
    let limit = 0.1
    #expect(MainThreadTurns.longestTurn == .milliseconds(100))
    var turns = MainThreadTurns(from: at(0))
    #expect(turns.reached(.beforeTimers, at: at(limit)) == nil)
    #expect(turns.reached(.beforeTimers, at: at(1)) != nil)
    #expect(turns.reached(.beforeWaiting, at: at(1.1)) == nil)
    #expect(turns.reached(.afterWaiting, at: at(60)) == nil)
    #expect(turns.reached(.beforeTimers, at: at(60.1)) == nil)
    #expect(turns.reached(.beforeWaiting, at: at(60.5)) != nil)
    var started = MainThreadTurns(from: at(0))
    #expect(started.reached(.beforeTimers, at: at(3)) != nil)
}

@Test func sleepWakeAndUserSwitchingLoseTheProof() {
    #expect(
        Set(AppPresenceWatch.interruptions) == [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
    )
    for name in AppPresenceWatch.interruptions + AppPresenceWatch.changes {
        let world = World([notes])
        let presence = presence(world)
        let center = NotificationCenter()
        let watching = AppPresenceWatch(presence, center: center, runLoop: CFRunLoopGetCurrent())
        watch(presence, world, through: 20) { second in
            if second == 10 { center.post(name: name, object: nil) }
        }
        #expect(presence.bundleIDs(from: at(10), through: at(10)) == nil)
        #expect(presence.bundleIDs(from: at(14), through: at(14)) == nil)
        #expect(presence.bundleIDs(from: at(16), through: at(16)) != nil)
        watching.stop()
    }
}

@Test func watchingStartsWithoutProofAndEndsWhenStopped() {
    let world = World([notes])
    let presence = presence(world)
    let center = NotificationCenter()
    var watching: AppPresenceWatch?
    watch(presence, world, through: 20) { second in
        if second == 6 {
            watching = AppPresenceWatch(presence, center: center, runLoop: CFRunLoopGetCurrent())
        }
        if second == 12 {
            watching?.stop()
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
    }
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)
    #expect(presence.bundleIDs(from: at(13), through: at(13)) != nil)
}

private enum Work: CaseIterable { case block, timer, lateObserver, earlyObserver }

private func longestStall(during work: Work) async -> Duration? {
    await withCheckedContinuation { finished in
        let thread = Thread {
            let loop: CFRunLoop = CFRunLoopGetCurrent()
            let stalls = Stalls()
            let watching = MainThreadWatch(on: loop) { stalls.add($0) }
            let soon = CFAbsoluteTimeGetCurrent() + 0.05
            var hasWorked = false
            let slow = {
                guard !hasWorked else { return }
                hasWorked = true
                Thread.sleep(forTimeInterval: 0.6)
            }
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, soon, 0.05, 0, 0) { _ in
                if work == .timer { slow() }
            }
            CFRunLoopAddTimer(loop, keepAlive, .commonModes)
            switch work {
            case .block:
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { slow() }
            case .timer:
                break
            case .lateObserver, .earlyObserver:
                let observer = CFRunLoopObserverCreateWithHandler(
                    nil,
                    CFRunLoopActivity.beforeWaiting.rawValue,
                    true,
                    work == .lateObserver ? 2_000_000 : -2_000_000
                ) { _, _ in slow() }
                CFRunLoopAddObserver(loop, observer, .commonModes)
            }
            CFRunLoopRunInMode(.defaultMode, 1.5, false)
            watching.stop()
            finished.resume(returning: stalls.longest)
        }
        thread.start()
    }
}

private final class Stalls: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Duration] = []
    var longest: Duration? { lock.withLock { all.max() } }
    func add(_ stall: Duration) { lock.withLock { all.append(stall) } }
}

@Test func everyKindOfWorkOnTheThreadIsTimed() async throws {
    for work in Work.allCases {
        let longest = try #require(await longestStall(during: work), "\(work)")
        #expect(longest >= .milliseconds(600), "\(work)")
    }
}

@Test func aHelperCountsAsTheAppItIsInside() {
    let bundles = EnclosingBundles { app in
        ["Vault.app": vault.bundleID, "Tool.app": tool.bundleID][app.lastPathComponent]
    }
    func inside(_ path: String) -> Set<String>? {
        bundles.bundleIDs(of: URL(filePath: path), process: 73)
    }
    #expect(inside("/Lab/Vault.app/Contents/Resources/helper") == [vault.bundleID])
    #expect(
        inside("/Lab/Vault.app/Contents/Tool.app/Contents/MacOS/x") == [
            vault.bundleID, tool.bundleID,
        ]
    )
    #expect(inside("/Lab/helper") == [])
    #expect(inside("/Lab/Vault.app/Contents/Gone.app/Contents/MacOS/x") == nil)
    #expect(bundles.bundleIDs(of: nil, process: 73) == nil)

    func namedWithHelper(inside bundleID: String?) -> Set<String>? {
        let helper = RunningApp(processID: 73, bundleID: "", insideBundleIDs: bundleID.map { [$0] })
        let world = World([notes, helper])
        let presence = presence(world)
        watch(presence, world, through: 10)
        return presence.bundleIDs(from: at(8), through: at(8))
    }
    #expect(namedWithHelper(inside: vault.bundleID) == nil)
    #expect(namedWithHelper(inside: nil) == nil)
    #expect(namedWithHelper(inside: tool.bundleID) == [notes.bundleID, tool.bundleID])
}

@Test func aSlowSurveyCannotVouchForTheTimeBeforeItFinished() {
    let world = World([notes])
    let presence = presence(world)
    for second in 0...30 {
        world.set(Double(second))
        presence.look()
        if (11...14).contains(second) { continue }
        survey(
            presence,
            at: second == 15 ? 10.5 : Double(second),
            excepted: second <= 10 ? [11] : []
        )
    }
    for time in [11.0, 14, 16, 19.5] {
        #expect(presence.bundleIDs(from: at(time), through: at(time)) == nil)
    }
    #expect(presence.bundleIDs(from: at(20), through: at(20)) == [notes.bundleID])
}

@Test func aSlowSurveyCoversOnlyPicturesFromBeforeItStarted() {
    for excepted in [Set<UInt32>(), [11]] {
        let world = World([notes])
        let presence = presence(world)
        for second in 0...20 {
            world.set(Double(second))
            presence.look()
            if (9...11).contains(second) { continue }
            survey(
                presence,
                at: second == 12 ? 8.5 : Double(second),
                excepted: second == 12 ? excepted : []
            )
            if second == 12 {
                #expect(presence.bundleIDs(from: at(9), through: at(9)) == nil)
                #expect(
                    (presence.bundleIDs(from: at(8.5), through: at(8.5)) != nil)
                        == excepted.isEmpty
                )
            }
        }
        #expect((presence.bundleIDs(from: at(16), through: at(16)) != nil) == excepted.isEmpty)
        #expect(presence.bundleIDs(from: at(18), through: at(18)) != nil)
    }
}

private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable (AppPresence.Reading?) -> Void] = []
    func hold(_ done: @escaping @Sendable (AppPresence.Reading?) -> Void) {
        lock.withLock { waiting.append(done) }
    }
    func take() -> [@Sendable (AppPresence.Reading?) -> Void] {
        lock.withLock {
            defer { waiting = [] }
            return waiting
        }
    }
    func give(_ reading: AppPresence.Reading) {
        for done in take() { done(reading) }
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
    panelAt panel: Set<Int> = [],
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
        listWindows: {
            let isShown = panel.contains { at(Double($0)) == world.now }
            return isShown ? [panelWindow, listed] : [listed]
        },
        now: { world.now }
    )
    let plan = CaptureFilterPlan.make(
        apps: [
            ScreenApp(processID: notes.processID, bundleID: notes.bundleID),
            ScreenApp(processID: panelApp.processID, bundleID: panelApp.bundleID),
        ],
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

@Test func aSystemPanelOnScreenMeansNoAppListEvenBetweenSurveys() async throws {
    let lists = await shared(World([notes, panelApp]), panelAt: [7])

    try #require(lists.count == 14)
    #expect(lists[5] != nil)
    #expect(lists[6] == nil && lists[7] == nil)
    #expect(lists[8] != nil)
}

@Test func aSystemPanelCountsOnlyWhileItIsOnScreen() {
    let frames = [
        CGRect(x: 0, y: 0, width: 1_200, height: 800), CGRect(x: 8, y: 47, width: 180, height: 180),
    ]
    for (bundleID, layer) in [
        ("com.apple.notificationcenterui", 21), ("com.apple.notificationcenterui", -2_147_483_601),
        ("com.apple.UserNotificationCenter", 8), ("com.apple.chrono.WidgetRenderer-Activities", 25),
    ] {
        for (frame, shown) in [(frames[0], true), (frames[1], true), (frames[0], false)] {
            let app = RunningApp(processID: panelApp.processID, bundleID: bundleID)
            let list = named(app: app) { presence, second in
                let window = ScreenWindow(
                    windowID: 15,
                    processID: app.processID,
                    title: "",
                    frame: frame,
                    isOnScreen: shown || second < 2,
                    layer: layer
                )
                survey(presence, at: second, apps: [notes, app], windows: [notesWindow, window])
            }
            #expect((list == nil) == shown)
        }
    }
}

@Test func savedPicturesNameWindowlessAppsSoLaterRulesCanFindThem() async throws {
    let lists = await shared(World([notes, tool, recallApp]))

    try #require(lists.count == 14)
    #expect(lists.prefix(4).allSatisfy { $0 == nil })
    for list in lists.dropFirst(4) {
        #expect(list?.bundleIDs == [panelApp.bundleID, notes.bundleID, tool.bundleID])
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

@Test func anAppIsReadFromItsOwnFolder() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    func make(_ name: String, _ info: [String: String]?) throws -> URL {
        let app = folder.appending(path: name)
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        if let info {
            try (info as NSDictionary).write(to: contents.appending(path: "Info.plist"))
        }
        return app
    }
    let named = try make("Named.app", ["CFBundleIdentifier": vault.bundleID])
    #expect(EnclosingBundles.identifier(of: named) == vault.bundleID)
    #expect(EnclosingBundles.identifier(of: try make("Plain.app", ["Key": "Value"])) == "")
    #expect(EnclosingBundles.identifier(of: try make("Broken.app", nil)) == nil)
    #expect(EnclosingBundles.identifier(of: folder.appending(path: "Gone.app")) == nil)

    let bundles = EnclosingBundles()
    let helper = named.appending(path: "Contents/helper")
    #expect(bundles.bundleIDs(of: helper, process: 1) == [vault.bundleID])
    try FileManager.default.removeItem(at: named)
    #expect(bundles.bundleIDs(of: helper, process: 1) == [vault.bundleID])
    #expect(bundles.bundleIDs(of: helper, process: 2) == nil)
}

private func picture(at seconds: Double) throws -> ScreenFrame {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
    var frame = ScreenFrame(
        pixelBuffer: try #require(buffer),
        capturedAt: Date(timeIntervalSince1970: 1_000),
        displayID: 1,
        heldAt: at(seconds)
    )
    let apps = VisibleApps(bundleIDs: [notes.bundleID], browserWindows: 0)
    frame.apps = apps
    frame.shareApps = apps
    return frame
}

@Test func aLatePictureNeedsProofFromWhenItWasDrawn() throws {
    let world = World([notes])
    let presence = presence(world)
    watch(presence, world, through: 30) { second in
        world.run(second == 10 ? [notes, vault] : [notes])
    }
    var frame = try picture(at: 20)
    #expect(presence.judged(frame).refusal == nil)
    frame.drawnAt = at(12)
    #expect(presence.judged(frame).refusal == .excludedApp)
}

private func sharing(
    showing token: UUID?,
    during reading: AppPresence.Reading,
    at seconds: ClosedRange<Int>
) throws -> ShareRefusal? {
    let world = World([notes])
    let presence = presence(world)
    watch(presence, world, through: 20) { second in
        world.show(seconds.contains(second) ? reading : .init(apps: [notes]))
    }
    var frame = try picture(at: 10)
    frame.ownWindow = token
    let judged = presence.judged(frame)
    #expect((judged.frame.shareApps == nil) == (judged.refusal != nil))
    return judged.refusal
}

@Test func anApprovedRecallWindowCountsUnlessThePictureIsMarkedWithIt() throws {
    typealias Window = AppPresence.OwnWindow
    let approved = Window(isNormal: true, isApproved: true)
    func read(_ windows: Window...) -> AppPresence.Reading {
        AppPresence.reading([notes], own: windows)
    }
    for seconds in [0...20, 8...8, 12...12] {
        #expect(try sharing(showing: UUID(), during: read(approved), at: seconds) == nil)
        #expect(try sharing(showing: nil, during: read(approved), at: seconds) == .recallWindow)
        for other in [
            Window(isNormal: true), Window(isMinimized: true),
            Window(isMinimized: true, isApproved: true),
        ] {
            let reading = read(approved, other)
            #expect(try sharing(showing: UUID(), during: reading, at: seconds) == .recallWindow)
        }
    }
    #expect(read(Window(), Window(isApproved: true)) == .init(apps: [notes]))
}

@Test func everyRefusedPictureHasAReason() throws {
    let cases: [(AppPresence.Reading, ShareRefusal)] = [
        (.init(apps: [notes, vault]), .excludedApp),
        (.init(apps: [RunningApp(processID: 73, bundleID: "", insideBundleIDs: nil)]), .unreadable),
        (.init(apps: []), .unreadable),
        (.init(apps: [notes], ownWindowShown: true), .recallWindow),
    ]
    for (reading, refusal) in cases {
        #expect(try sharing(showing: nil, during: reading, at: 10...10) == refusal)
    }
    var tally = ShareTally()
    #expect(tally.line == nil)
    #expect(tally.total == nil)
    for refusal in [nil, nil, .lateAnswer, .excludedApp, .excludedApp] as [ShareRefusal?] {
        tally.count(refusal)
    }
    #expect(
        tally.line
            == "app check: 2 pictures passed, 3 refused (2 excluded app open, 1 late answer)"
    )
}

@Test func manyShortTurnsInARowAreAStall() {
    var turns = MainThreadTurns(from: at(0))
    _ = turns.reached(.beforeWaiting, at: at(0))
    _ = turns.reached(.afterWaiting, at: at(1))
    #expect(turns.reached(.beforeTimers, at: at(1.06)) == nil)
    #expect(turns.reached(.beforeTimers, at: at(1.12)) != nil)
    #expect(turns.reached(.beforeTimers, at: at(1.18)) == nil)
    #expect(turns.reached(.beforeWaiting, at: at(1.24)) != nil)
    #expect(turns.reached(.afterWaiting, at: at(9)) == nil)
}

@Test func aRestMustBeRealToEndABusyStretch() {
    for (rest, isStall) in [(0.0, true), (0.003, true), (0.007, false)] {
        var turns = MainThreadTurns(from: at(0))
        var time = 0.0
        var stalls = 0
        for _ in 0..<6 {
            time += 0.045
            if turns.reached(.beforeTimers, at: at(time)) != nil { stalls += 1 }
            if turns.reached(.beforeWaiting, at: at(time)) != nil { stalls += 1 }
            time += rest
            if turns.reached(.afterWaiting, at: at(time)) != nil { stalls += 1 }
        }
        #expect((stalls > 0) == isStall)
    }
}

@Test func aStallSeenByTheWatcherLosesTheProof() {
    let world = World([notes])
    let presence = presence(world)
    let loop: CFRunLoop = CFRunLoopGetCurrent()
    let watching = AppPresenceWatch(presence, center: NotificationCenter(), runLoop: loop)
    watch(presence, world, through: 20) { second in
        guard second == 10 else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            Thread.sleep(forTimeInterval: 0.3)
        }
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
    }
    watching.stop()
    #expect(presence.bundleIDs(from: at(14), through: at(14)) == nil)
    #expect(presence.bundleIDs(from: at(16), through: at(16)) != nil)
}
