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
    change: (inout CaptureFilterPlan) -> Void = { _ in }
) {
    let listed = apps.map { ScreenApp(processID: $0.processID, bundleID: $0.bundleID) }
    var plan = CaptureFilterPlan.make(
        apps: listed,
        windows: windows,
        exclusions: rules,
        ownProcessID: recallApp.processID,
        ownBundleID: recall,
        recordingEvidence: true
    )
    change(&plan)
    presence.surveyed(apps: listed, windows: windows, plan: plan, at: at(seconds))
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
    let helper = RunningApp(
        processID: 71,
        bundleID: "org.example.vault.menu",
        showsInterface: false
    )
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

@Test func anExcludedOrPrivateWindowAnywhereMeansNoAppList() {
    let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    func window(_ title: String, app: RunningApp = notes, shown: Bool = false) -> ScreenWindow {
        ScreenWindow(
            windowID: 12,
            processID: app.processID,
            title: title,
            frame: frame,
            isOnScreen: shown
        )
    }
    let otherRecall = RunningApp(processID: 98, bundleID: recall)
    let cases: [([RunningApp], ScreenWindow, (inout CaptureFilterPlan) -> Void)] = [
        ([notes], window("Private Browsing"), { _ in }),
        ([notes], window("Bank"), { $0.exceptedWindowIDs.insert(12) }),
        ([notes], window("Bank"), { $0.localOnlyBrowserWindows[12] = "Bank" }),
        ([notes, otherRecall], window("Timeline", app: otherRecall), { _ in }),
        ([notes, vault], window("Groceries"), { _ in }),
    ]
    for (apps, extra, change) in cases {
        let world = World([notes])
        let presence = presence(world)
        for second in 0...10 {
            world.set(Double(second))
            presence.look()
            guard second == 5 else {
                survey(presence, at: Double(second))
                continue
            }
            survey(presence, at: 5, apps: apps, windows: [notesWindow, extra], change: change)
        }
        #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)
    }
}

@Test func recordingPrivateWindowsDoesNotMakeThemShareable() {
    var recorded = rules
    recorded.recordsPrivateWindows = true
    let world = World([notes])
    let presence = presence(world, exclusions: recorded)
    watch(presence, world, through: 4)
    let hidden = ScreenWindow(
        windowID: 12,
        processID: notes.processID,
        title: "Private Browsing",
        isOnScreen: false
    )
    for second in 5...10 {
        world.set(Double(second))
        presence.look()
        survey(presence, at: Double(second), windows: [notesWindow, hidden])
    }
    #expect(presence.bundleIDs(from: at(8), through: at(8)) == nil)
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
