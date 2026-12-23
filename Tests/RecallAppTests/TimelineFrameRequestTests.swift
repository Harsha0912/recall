import Foundation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import Testing

@testable import RecallApp

private final class HeldSaves: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [[ClosedRange<Date>]] = []
    private var wanted: [@Sendable () async -> Bool] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var holding = true

    var entries: [[ClosedRange<Date>]] { lock.withLock { saved } }
    var checks: [@Sendable () async -> Bool] { lock.withLock { wanted } }

    func save(
        _ ranges: [ClosedRange<Date>],
        _ isWanted: @escaping @Sendable () async -> Bool
    ) async {
        await withCheckedContinuation { continuation in
            let hold = lock.withLock { () -> Bool in
                saved.append(ranges)
                wanted.append(isWanted)
                if holding { waiting.append(continuation) }
                return holding
            }
            if !hold { continuation.resume() }
        }
    }

    func release() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            holding = false
            defer { waiting = [] }
            return waiting
        }
        for continuation in ready {
            continuation.resume()
        }
    }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ offset: TimeInterval) -> Date { start.addingTimeInterval(offset) }

private func screen() -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: at(0),
                appName: "Notes",
                bundleID: "test.Notes",
                windowTitle: "Synthetic",
                text: "Synthetic planning notes",
                source: .accessibility
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

@MainActor
private func open(
    _ saves: HeldSaves,
    in frames: TimelineFrameSaves,
    first: ClosedRange<Date> = at(0)...at(30),
    isShowing: @escaping @MainActor () -> Bool = { true }
) -> TimelineFrameSaves.Request {
    frames.timelineOpened(
        [screen()],
        ranges: { _ in [first] },
        isShowing: isShowing,
        save: { await saves.save($0, $1) }
    )
}

@MainActor
@Test func requestsMadeWhileASaveRunsAreSentOnceAfterItAsOneMergedAsk() async throws {
    let frames = TimelineFrameSaves()
    let saves = HeldSaves()
    let request = open(saves, in: frames)
    try await waitUntil("save 1") { saves.entries.count >= 1 }

    for second in 30..<36 {
        request(at(Double(second))...at(Double(second + 1)))
    }
    request(at(50)...at(51))
    try await Task.sleep(for: .milliseconds(50))
    #expect(saves.entries.count == 1)

    saves.release()
    try await waitUntil("save 2") { saves.entries.count >= 2 }
    try await Task.sleep(for: .milliseconds(50))

    #expect(saves.entries == [[at(0)...at(30)], [at(30)...at(36), at(50)...at(51)]])
    #expect(await saves.checks[1]())
}

@MainActor
@Test func anEarlierTimelinesRequestsNeverReachALaterOne() async throws {
    let frames = TimelineFrameSaves()
    let saves = HeldSaves()
    saves.release()
    let earlier = open(saves, in: frames)
    try await waitUntil("save 1") { saves.entries.count >= 1 }
    let later = open(saves, in: frames, first: at(100)...at(130))
    try await waitUntil("save 2") { saves.entries.count >= 2 }

    earlier(at(30)...at(40))
    later(at(130)...at(131))
    try await waitUntil("save 3") { saves.entries.count >= 3 }
    try await Task.sleep(for: .milliseconds(50))

    #expect(saves.entries == [[at(0)...at(30)], [at(100)...at(130)], [at(130)...at(131)]])
    #expect(await !saves.checks[0]())
    #expect(await saves.checks[2]())
}

@MainActor
@Test func aTimelineHiddenBeforeItsMergedAskIsSentAsksForNothingMore() async throws {
    let frames = TimelineFrameSaves()
    let saves = HeldSaves()
    var showing = true
    let request = open(saves, in: frames) { showing }
    try await waitUntil("save 1") { saves.entries.count >= 1 }

    request(at(30)...at(31))
    showing = false
    saves.release()
    try await Task.sleep(for: .milliseconds(100))
    request(at(31)...at(32))
    try await Task.sleep(for: .milliseconds(50))

    #expect(saves.entries == [[at(0)...at(30)]])
    #expect(await !saves.checks[0]())
}

@MainActor
@Test func mergingJoinsOnlyRangesThatTouchAndNeverTheGapsBetween() {
    let merged = TimelineFrameSaves.merged([
        at(20)...at(25), at(0)...at(5), at(5)...at(8), at(3)...at(4), at(9)...at(10),
    ])

    #expect(merged == [at(0)...at(8), at(9)...at(10), at(20)...at(25)])
    #expect(TimelineFrameSaves.merged([]).isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func replayRetriesAnInterruptedWindowWhenSettingsCloses() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let panel = SearchPanelModel()
    panel.update(audioState(nil), search: fixture.panel.search)
    let player = TimelinePlayerModel(now: { at(30) })
    let session = try #require(panel.showRecent(player: player))
    defer { panel.closeTimeline() }
    let frames = TimelineFrameSaves()
    let saves = HeldSaves()
    defer { saves.release() }
    player.requestSave = frames.timelineOpened(
        [],
        ranges: { _ in [] },
        isShowing: { [weak panel, weak session] in
            guard let session else { return false }
            return panel?.visibleTimeline === session
        },
        save: { await saves.save($0, $1) }
    )
    await player.load(items: [], context: fixture.context)
    try await waitUntil("save 1") { saves.entries.count >= 1 }
    let page = SettingsModel(
        dataDirectory: fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in Issue.record("Unexpected settings action") }
    )
    panel.showSettings(page, starting: false)
    #expect(await !saves.checks[0]())
    saves.release()
    await player.refreshRecent()
    #expect(saves.entries == [[at(0)...at(30)]])
    panel.returnToSearch()
    try await waitUntil("save 2") { saves.entries.count >= 2 }
    #expect(saves.entries == [[at(0)...at(30)], [at(0)...at(30)]])
    #expect(await saves.checks[1]())
}

@MainActor @Test(.timeLimit(.minutes(10)))
func selectedTimelineRetriesOnlyWhileTheSameSelectionIsAccessible() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(20, updated: 23)
    let player = TimelinePlayerModel(
        refreshDelay: .milliseconds(20),
        watchWindow: (.milliseconds(100), .milliseconds(300)),
        now: { fixture.start.addingTimeInterval(30) }
    )
    let panel = SearchPanelModel()
    let frames = TimelineFrameSaves()
    let saves = HeldSaves()
    defer { saves.release() }
    var accessible = true
    panel.showTimeline([shot], canAccess: { accessible }, player: player)
    defer { panel.closeTimeline() }
    let session = try #require(panel.timeline)
    panel.requestSelectionFrames(
        using: frames,
        ranges: { _ in [at(0)...at(30)] },
        allowed: { true },
        save: { await saves.save($0, $1) }
    )
    try await waitUntil("save 1") { saves.entries.count >= 1 }
    let page = SettingsModel(
        dataDirectory: fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in Issue.record("Unexpected settings action") }
    )
    await player.load(items: [shot], context: fixture.context)
    player.seek(to: 0.5)
    panel.showSettings(page, starting: false)
    #expect(await !saves.checks[0]())
    saves.release()
    await player.watched()
    #expect(player.frameStage == .missing)
    try await fixture.movie(20.5, first: 0xFFFF_0000, second: 0xFF00_00FF)
    panel.returnToSearch()
    #expect(player.frameStage == .saving)
    try await waitUntil("save 2") { saves.entries.count >= 2 }
    await player.watched()
    await player.settled()
    #expect(player.frameStage == .shown)
    #expect(player.frame?.record.capturedAt == fixture.start.addingTimeInterval(20.5))
    #expect(panel.timeline === session)
    #expect(saves.entries == [[at(0)...at(30)], [at(0)...at(30)]])
    #expect(await !saves.checks[0]())
    #expect(await saves.checks[1]())
    panel.showSettings(page, starting: false)
    accessible = false
    panel.returnToSearch()
    #expect(await !saves.checks[1]())
    accessible = true
    panel.showTimeline([screen()])
    session.requestSelectionFrames?()
    #expect(await !saves.checks[1]())
    #expect(saves.entries.count == 2)
}
