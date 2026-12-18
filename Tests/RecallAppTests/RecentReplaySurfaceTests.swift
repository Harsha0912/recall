import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private let base = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ offset: TimeInterval) -> Date { base.addingTimeInterval(offset) }

private func moment(_ offset: TimeInterval, updated: TimeInterval? = nil) -> Moment {
    Moment(
        timestamp: at(offset),
        appName: "Notes",
        bundleID: "test.replay",
        windowTitle: "Synthetic",
        text: "Synthetic replay notes",
        source: .accessibility,
        updatedAt: updated.map(at)
    )
}

private func row(_ name: String, at offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: at(offset),
                appName: name,
                bundleID: "test.replay",
                windowTitle: "Plan",
                text: "Synthetic \(name)",
                source: .accessibility
            )
        ),
        snippet: name,
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
private final class Flag {
    var on = true
}

@MainActor
private final class Opened {
    var sessions: [TimelineSession] = []
}

@MainActor
private func openPanel(_ fixture: PanelSearchFixture?) throws -> (
    SearchPanelController, SearchPanelModel, Opened
) {
    var state = MenuState()
    state.isDatabaseOpen = true
    let panel = SearchPanelController()
    let opened = Opened()
    panel.recentOpened = { _, session in opened.sessions.append(session) }
    let model = try #require(panel.prepare(search: fixture?.search, state: state))
    return (panel, model, opened)
}

@MainActor @Test func recentReplayOpensOverTheSearchAndBackRestoresIt() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (panel, model, opened) = try openPanel(fixture)
    model.request.query = "plan"
    model.period = .week
    let rows = [row("Third", at: 30), row("Second", at: 20), row("First", at: 10)]
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    model.move(1)
    model.marks.toggle(at: 2)
    let request = model.request
    let marked = model.marks.selection
    let focus = model.focus

    #expect(panel.handle(15, [.command, .option]))
    let session = try #require(model.timeline)
    #expect(session.isRecent && session.items.isEmpty)
    #expect(session.player.recent != nil)
    #expect(opened.sessions.count == 1 && opened.sessions.first === session)

    #expect(panel.handle(125))
    #expect(panel.handle(36))
    #expect(model.selection == 1 && model.detail == nil && model.timeline === session)

    #expect(panel.handle(15, [.command, .option]))
    #expect(model.timeline == nil)
    #expect(model.request == request && model.period == .week && model.items == rows)
    #expect(model.selection == 1 && model.marks.selection == marked)
    #expect(model.focus == focus + 1)

    panel.enterRecent()
    let again = try #require(model.timeline)
    #expect(again !== session && again.isRecent)
    #expect(panel.handle(53))
    #expect(model.timeline == nil && model.request == request && model.selection == 1)
    #expect(opened.sessions.count == 2)
}

@MainActor @Test func recentReplayStartsWithNoResultsAndOpensOnce() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (panel, model, opened) = try openPanel(fixture)
    #expect(model.items.isEmpty)

    panel.enterRecent()
    let session = try #require(model.timeline)
    #expect(session.isRecent)
    panel.enterRecent()
    #expect(model.timeline === session)
    #expect(opened.sessions.count == 1)

    model.showTimeline([])
    #expect(model.timeline === session)
}

@MainActor @Test func recentReplayReplacesAnOpenSelectionTimelineAndReturnsToItsMoment() throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (panel, model, _) = try openPanel(fixture)
    let rows = [row("Second", at: 20), row("First", at: 10)]
    model.accept(SearchResponse(items: rows, mode: .keyword), for: model.request)
    model.open()
    #expect(model.detail == rows[0])
    model.showTimeline([rows[0]])
    let selected = try #require(model.timeline)

    #expect(panel.handle(15, [.command, .option]))
    let recent = try #require(model.timeline)
    #expect(recent !== selected && recent.isRecent)

    #expect(panel.handle(53))
    #expect(model.timeline == nil && model.detail == rows[0])
}

@MainActor @Test func recentReplayNeedsOpenHistory() throws {
    let (panel, model, opened) = try openPanel(nil)
    #expect(model.search == nil)
    #expect(panel.handle(15, [.command, .option]))
    panel.enterRecent()
    #expect(model.timeline == nil)
    #expect(opened.sessions.isEmpty)
}

@MainActor @Test func lostAccessTurnsTheRecentSessionOff() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (panel, model, _) = try openPanel(fixture)
    panel.enterRecent()
    let session = try #require(model.timeline)
    let allowed = Flag()
    let gate = model.gate(session) { allowed.on }
    #expect(gate())
    allowed.on = false
    #expect(!gate())
    for _ in 0..<20 where model.timeline != nil { await Task.yield() }
    #expect(model.timeline == nil)
    #expect(!gate())
}

@MainActor @Test func lostAccessLeavesTheSelectionTimelineToShowItsNotice() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (_, model, _) = try openPanel(fixture)
    model.showTimeline([row("First", at: 10)])
    let session = try #require(model.timeline)
    let gate = model.gate(session) { false }
    #expect(!gate())
    for _ in 0..<20 { await Task.yield() }
    #expect(model.timeline === session)
}

@MainActor @Test func recentGateRefusesAReplacedSessionWithoutClosingTheNewOne() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let (panel, model, _) = try openPanel(fixture)
    panel.enterRecent()
    let first = try #require(model.timeline)
    let gate = model.gate(first) { false }
    model.closeTimeline()
    panel.enterRecent()
    let second = try #require(model.timeline)
    #expect(!gate())
    for _ in 0..<20 { await Task.yield() }
    #expect(model.timeline === second)
}

private final class Store {
    let shown: [Moment]
    var scanned: [ClosedRange<Date>] = []
    var carried: [Date] = []

    init(_ shown: [Moment]) { self.shown = shown }

    func ranges(_ asked: [ClosedRange<Date>], now: Date) -> [ClosedRange<Date>] {
        RecentFrameRanges.ranges(
            for: asked,
            now: now,
            moments: { window in
                self.scanned.append(window)
                return self.shown.filter {
                    $0.timestamp >= window.lowerBound && $0.timestamp < window.upperBound
                }
            },
            before: { lower in
                self.carried.append(lower)
                return self.shown.filter { $0.timestamp < lower }.max {
                    $0.timestamp < $1.timestamp
                }
            },
            nextMoment: { date in self.shown.map(\.timestamp).filter { $0 > date }.min() }
        )
    }
}

@Test func recentSavesStayInsideTheAskedWindowAndBeforeNow() {
    let store = Store([moment(20, updated: 30), moment(50, updated: 60), moment(95, updated: 99)])
    let now = at(100)
    let ranges = store.ranges([at(65)...at(130)], now: now)
    #expect(store.scanned == [at(65)...now])
    #expect(store.carried == [at(65)])
    #expect(ranges.count == 2)
    #expect(ranges.allSatisfy { $0.lowerBound >= at(65) && $0.upperBound <= now })
    #expect(ranges.first?.lowerBound == at(65))
    #expect(ranges.last?.upperBound == now)
}

@Test func recentSavesNeverReachFurtherBackThanAnHour() {
    let store = Store([moment(0, updated: 9_000)])
    let now = at(10_000)
    let floor = now.addingTimeInterval(-RecentFrameRanges.longest)
    let ranges = store.ranges([at(0)...now], now: now)
    #expect(store.scanned == [floor...now])
    #expect(store.carried == [floor])
    #expect(ranges.count == 1)
    #expect(ranges.allSatisfy { $0.lowerBound >= floor && $0.upperBound <= now })
}

@Test func recentSavesAskNothingForAWindowInTheFuture() {
    let store = Store([moment(90)])
    #expect(store.ranges([at(200)...at(230)], now: at(100)).isEmpty)
    #expect(store.scanned.isEmpty && store.carried.isEmpty)
}

@Test func recentSavesScanOnlyEachAskedPart() {
    let store = Store([moment(10, updated: 40)])
    let ranges = store.ranges([at(30)...at(35), at(36)...at(40)], now: at(60))
    #expect(store.scanned == [at(30)...at(35), at(36)...at(40)])
    #expect(ranges.allSatisfy { $0.lowerBound >= at(30) && $0.upperBound <= at(40) })
    #expect(ranges.count == 2)
}

@Test func recentSavesComeOnlyFromStoredScreenMoments() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    try database.moments.insert(moment(10, updated: 20))
    let inside = await RecentFrameRanges.load([at(0)...at(30)], now: at(30), database: database)
    #expect(!inside.isEmpty)
    #expect(inside.allSatisfy { $0.lowerBound >= at(0) && $0.upperBound <= at(30) })
    let later = await RecentFrameRanges.load([at(700)...at(730)], now: at(730), database: database)
    #expect(later.isEmpty)
}

@Test func recentSavesCarryALongOpenMomentFromFarBack() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    try database.moments.insert(moment(-50_000, updated: -10))
    try database.moments.insert(moment(0, updated: 3_000))
    let ranges = await RecentFrameRanges.load(
        [at(3_100)...at(3_130)],
        now: at(3_130),
        database: database
    )
    #expect(ranges == [at(3_100)...at(3_130)])
    let ended = await RecentFrameRanges.load(
        [at(5_000)...at(5_030)],
        now: at(5_030),
        database: database
    )
    #expect(ended.isEmpty)
}

@Test func replayMenuItemFollowsTheSearchGate() {
    func replay(_ state: MenuState) -> MenuButton? {
        MenuModel.entries(for: state).compactMap { entry -> MenuButton? in
            if case .button(let button) = entry, button.action == .openRecentReplay {
                return button
            }
            return nil
        }.first
    }
    var state = MenuState()
    state.isDatabaseOpen = true
    state.replayHotKey = HotKeyCombo(parsing: HotKeySettings.defaultReplay)
    #expect(replay(state)?.isEnabled == true)
    #expect(replay(state)?.shortcut?.text == "ctrl+opt+cmd+T")
    state.replayHotKey = nil
    #expect(replay(state)?.isEnabled == true && replay(state)?.shortcut == nil)
    state.isAway = true
    #expect(replay(state)?.isEnabled == false)
    state.isAway = false
    state.isAsleep = true
    #expect(replay(state)?.isEnabled == false)
    state.isAsleep = false
    state.openFailure = "Synthetic failure"
    #expect(replay(state)?.isEnabled == false)
    state.openFailure = nil
    state.isDatabaseOpen = false
    #expect(replay(state)?.isEnabled == false)
}

@MainActor @Test func nativeMenuRoutesReplayWithItsShortcut() throws {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.replayHotKey = HotKeyCombo(parsing: "ctrl+opt+cmd+T")
    var actions: [MenuAction] = []
    let renderer = StatusMenuRenderer { actions.append($0) }
    let menu = NSMenu()
    renderer.populate(menu, state: state)
    let item = try #require(menu.item(withTitle: "Replay Last 30 Seconds"))
    #expect(item.keyEquivalent == "t")
    #expect(item.keyEquivalentModifierMask == [.control, .option, .command])
    let target = try #require(item.target as? StatusMenuRenderer)
    let selector = try #require(item.action)
    _ = target.perform(selector, with: item)
    #expect(actions == [.openRecentReplay])
}

@Test func recentCaptureFollowsDiskHoldsWithoutChangingRecordingPreferences() {
    var state = MenuState()
    state.lastTick = .recording
    state.isDatabaseOpen = true
    state.diskSpace = .low
    #expect(RecentCapture(state, visualAllowed: true) == .screenOff)
    state.diskSpace = .nearlyFull
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.diskSpace = state.diskSpace.next(freeBytes: 2_000_000_000)
    #expect(RecentCapture(state, visualAllowed: true) == .screenOff)
    state.diskSpace = state.diskSpace.next(freeBytes: 6_000_000_000)
    #expect(RecentCapture(state, visualAllowed: true) == .recording)

    state.control.visualRecordEnabled = false
    state.diskSpace = .nearlyFull
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.diskSpace = .enough
    #expect(RecentCapture(state, visualAllowed: true) == .screenOff)
}

@Test func recentCaptureFollowsTheAppState() {
    var state = MenuState()
    state.lastTick = .recording
    state.isDatabaseOpen = true
    #expect(RecentCapture(state, visualAllowed: true) == .recording)
    #expect(RecentCapture(state, visualAllowed: false) == .screenOff)

    state.control.visualRecordEnabled = false
    #expect(RecentCapture(state, visualAllowed: true) == .screenOff)
    state.control.visualRecordEnabled = true

    state.control.screenAway = true
    #expect(RecentCapture(state, visualAllowed: true) == .screenOff)
    state.control.screenAway = false

    state.control.paused = true
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.control.paused = false

    state.isAway = true
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.isAway = false
    state.isAsleep = true
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.isAsleep = false

    state.control.isAway = true
    #expect(RecentCapture(state, visualAllowed: true) == .paused)
    state.control.isAway = false

    var unknown = state
    unknown.lastTick = nil
    #expect(RecentCapture(unknown, visualAllowed: true) == nil)
    unknown.lastTick = .needsPermission
    #expect(RecentCapture(unknown, visualAllowed: true) == nil)
    unknown.lastTick = .failed("Synthetic failure")
    #expect(RecentCapture(unknown, visualAllowed: true) == nil)
    unknown = state
    unknown.openFailure = "Synthetic failure"
    #expect(RecentCapture(unknown, visualAllowed: true) == nil)
    unknown = state
    unknown.isDatabaseOpen = false
    unknown.upgrade = UpgradeProgress(toVersion: 6, done: 1, total: 2)
    #expect(RecentCapture(unknown, visualAllowed: true) == nil)
    #expect(RecentCapture(nil, visualAllowed: true) == nil)
}

private final class Witness: Sendable {}

private final class SaveCount: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [[ClosedRange<Date>]] = []

    var entries: [[ClosedRange<Date>]] { lock.withLock { saved } }

    func add(_ ranges: [ClosedRange<Date>]) { lock.withLock { saved.append(ranges) } }

    func wait(for count: Int) async throws {
        for _ in 0..<500 where entries.count < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(entries.count >= count)
    }
}

@MainActor @Test func aClosedTimelinesSaveClosuresGoAwayWithItsRequest() async throws {
    let frames = TimelineFrameSaves()
    let count = SaveCount()
    weak var held: Witness?
    var request: TimelineFrameSaves.Request?
    do {
        let witness = Witness()
        held = witness
        request = frames.timelineOpened(
            [],
            ranges: { _ in [at(0)...at(30)] },
            isShowing: { withExtendedLifetime(witness) { true } },
            save: { ranges, _ in
                withExtendedLifetime(witness) { count.add(ranges) }
            }
        )
    }
    try await count.wait(for: 1)
    request?(at(30)...at(31))
    try await count.wait(for: 2)
    try await Task.sleep(for: .milliseconds(50))
    #expect(held != nil)

    request = nil
    for _ in 0..<100 where held != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(held == nil)

    let later = frames.timelineOpened(
        [],
        ranges: { _ in [at(100)...at(130)] },
        isShowing: { true },
        save: { ranges, _ in count.add(ranges) }
    )
    try await count.wait(for: 3)
    later(at(130)...at(131))
    try await count.wait(for: 4)
    #expect(count.entries.suffix(2) == [[at(100)...at(130)], [at(130)...at(131)]])
}

@MainActor @Test func aReplacedTimelinesRequestNeverReachesTheNewOne() async throws {
    let frames = TimelineFrameSaves()
    let count = SaveCount()
    let earlier = frames.timelineOpened(
        [],
        ranges: { _ in [] },
        isShowing: { true },
        save: { ranges, _ in count.add(ranges) }
    )
    let later = frames.timelineOpened(
        [],
        ranges: { _ in [] },
        isShowing: { true },
        save: { ranges, _ in count.add(ranges) }
    )
    earlier(at(0)...at(5))
    later(at(10)...at(15))
    try await count.wait(for: 1)
    try await Task.sleep(for: .milliseconds(50))
    #expect(count.entries == [[at(10)...at(15)]])
}

private final class CutLog: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [(Date, @Sendable () async -> Bool)] = []

    var entries: [(Date, @Sendable () async -> Bool)] { lock.withLock { asked } }

    func add(_ cutoff: Date, _ isWanted: @escaping @Sendable () async -> Bool) {
        lock.withLock { asked.append((cutoff, isWanted)) }
    }
}

@MainActor @Test func recentReplayAsksForOneSpeechCutAtEntryWhileShown() async throws {
    let log = CutLog()
    let showing = Flag()
    RecentSpeechCut.request(at: at(5), isShowing: { showing.on }) { cutoff, isWanted in
        log.add(cutoff, isWanted)
    }
    for _ in 0..<50 where log.entries.isEmpty { await Task.yield() }
    let entry = try #require(log.entries.first)
    #expect(log.entries.count == 1)
    #expect(entry.0 == at(5))
    #expect(await entry.1())
    showing.on = false
    #expect(!(await entry.1()))

    RecentSpeechCut.request(at: at(9), isShowing: { false }) { cutoff, isWanted in
        log.add(cutoff, isWanted)
    }
    for _ in 0..<20 { await Task.yield() }
    #expect(log.entries.count == 1)
}
