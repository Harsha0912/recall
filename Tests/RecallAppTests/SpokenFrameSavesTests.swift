import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private actor AskedSource: CaptureSource {
    nonisolated let name = "Asked"
    private(set) var asked: [[ClosedRange<Date>]] = []

    func start() async throws {}
    func stop() async {}
    func statusLine() async -> String { "fine" }
    func apply(_ state: RecordingState) async {}

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        asked.append(ranges)
        return nil
    }
}

private final class WantedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [(ranges: [ClosedRange<Date>], isWanted: @Sendable () async -> Bool)] = []

    var ranges: [[ClosedRange<Date>]] { lock.withLock { saved.map(\.ranges) } }
    var checks: [@Sendable () async -> Bool] { lock.withLock { saved.map(\.isWanted) } }

    func add(_ ranges: [ClosedRange<Date>], _ isWanted: @escaping @Sendable () async -> Bool) {
        lock.withLock { saved.append((ranges, isWanted)) }
    }
}

private final class MovableNow: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

@MainActor
private final class Showing {
    var on = true
}

@MainActor
private func waitUntil(_ done: @MainActor () async -> Bool) async throws {
    for _ in 0..<500 {
        if await done() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private let base = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ offset: TimeInterval) -> Date { base.addingTimeInterval(offset) }

private func said(_ start: TimeInterval, _ end: TimeInterval, id: Int64 = 1) -> SearchItem {
    SearchItem(
        source: .audio(
            TranscriptRecord(
                id: id,
                audioSegmentID: 7,
                stream: .mic,
                startedAt: at(start),
                endedAt: at(end),
                speaker: "Speaker 1",
                text: "Synthetic speech"
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

private func shown(_ offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: at(offset),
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

private func speech(
    _ items: [SearchItem],
    now: TimeInterval,
    stored: (SearchItem.Source) -> SearchItem.Source? = { $0 },
    away: [DateInterval] = []
) -> [ClosedRange<Date>] {
    SpokenFrameRanges.speech(items, now: at(now), stored: stored) { start, end in
        away.filter { $0.end >= start && $0.start <= end }
    }
}

@MainActor
@Test func clickingARecentSpokenSelectionSavesItsBufferedScreenFramesEarly() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, updated: 30)
    let tape = try fixture.recording(10, seconds: 4)
    let spoken = try fixture.speech(10, length: 4, segment: tape)
    let database = fixture.context.database
    let now = fixture.start.addingTimeInterval(20)
    #expect(TimelineFrameRanges.ranges(of: [spoken]) { _ in nil }.isEmpty)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    let source = AskedSource()
    let live = LiveSources(sources: [source])
    await live.start(control: control)

    let frames = TimelineFrameSaves()
    frames.timelineOpened(
        [spoken],
        ranges: { await SpokenFrameRanges.load($0, now: now, database: database) },
        isShowing: { true },
        save: SpokenFrameRanges.rechecked([spoken], database: database, now: { now }) {
            await live.saveBuffered(capturedIn: $0, isWanted: $1)
        }
    )
    try await waitUntil { await !source.asked.isEmpty }
    try await Task.sleep(for: .milliseconds(50))

    let speechStart = fixture.start.addingTimeInterval(10)
    let speechEnd = fixture.start.addingTimeInterval(14)
    #expect(await source.asked == [[speechStart...speechEnd]])
    await live.stop()
}

@MainActor
@Test func aSpokenSelectionWithNoScreenToLinkOrAHiddenScreenAsksForNothing() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(10, seconds: 4)
    let spoken = try fixture.speech(10, length: 4, segment: tape)
    let now = fixture.start.addingTimeInterval(20)

    let bare = await SpokenFrameRanges.load([spoken], now: now, database: fixture.context.database)
    #expect(bare.isEmpty)

    _ = try fixture.moment(0, updated: 30)
    let hidden = fixture.context.database.hiding(ShareFilter(bundleIDs: ["test.Notes"]))
    #expect(await SpokenFrameRanges.load([spoken], now: now, database: hidden).isEmpty)
    #expect(
        await !SpokenFrameRanges.load([spoken], now: now, database: fixture.context.database)
            .isEmpty
    )
}

@MainActor
@Test func aSpokenSaveIsWithdrawnWhenItGoesStaleIsCrossedByAwayOrStopsShowing() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, updated: 30)
    let tape = try fixture.recording(10, seconds: 4)
    let spoken = try fixture.speech(10, length: 4, segment: tape)
    let database = fixture.context.database
    let clock = MovableNow(fixture.start.addingTimeInterval(20))
    let log = WantedLog()
    let showing = Showing()
    let saves = TimelineFrameSaves()

    saves.timelineOpened(
        [spoken],
        ranges: { await SpokenFrameRanges.load($0, now: clock.now, database: database) },
        isShowing: { showing.on },
        save: SpokenFrameRanges.rechecked([spoken], database: database, now: { clock.now }) {
            log.add($0, $1)
        }
    )
    try await waitUntil { !log.ranges.isEmpty }
    let isWanted = try #require(log.checks.first)
    #expect(await isWanted())

    showing.on = false
    #expect(await !isWanted())
    showing.on = true
    #expect(await isWanted())

    clock.now = fixture.start.addingTimeInterval(14 + TimelineEvidence.recentLimit)
    #expect(await !isWanted())
    clock.now = fixture.start.addingTimeInterval(20)
    #expect(await isWanted())

    try database.moments.recordAway(
        from: fixture.start.addingTimeInterval(16),
        to: fixture.start.addingTimeInterval(18)
    )
    #expect(await !isWanted())
}

@MainActor
@Test func aSpokenSaveIsWithdrawnWhenItsRecordIsDeletedOrReinsertedWithOtherWords() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, updated: 30)
    let tape = try fixture.recording(10, seconds: 4)
    let spoken = try fixture.speech(10, length: 4, segment: tape)
    let log = WantedLog()
    let heard = fixture.start.addingTimeInterval(10)...fixture.start.addingTimeInterval(14)
    let now = fixture.start.addingTimeInterval(20)
    let saves = TimelineFrameSaves()
    saves.timelineOpened(
        [spoken],
        ranges: { _ in [heard] },
        isShowing: { true },
        save: SpokenFrameRanges.rechecked(
            [spoken],
            database: fixture.context.database,
            now: { now }
        ) { log.add($0, $1) }
    )
    try await waitUntil { !log.ranges.isEmpty }
    let isWanted = try #require(log.checks.first)
    #expect(await isWanted())

    try fixture.context.database.transcripts.delete(
        from: fixture.start.addingTimeInterval(10),
        to: fixture.start.addingTimeInterval(14)
    )
    #expect(await !isWanted())
    _ = try fixture.speech(10, length: 4, segment: tape, text: "Replaced words")
    #expect(await !isWanted())
}

@MainActor
@Test func aSpokenSelectionThatIsNotShowingAsksForNothing() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, updated: 30)
    let tape = try fixture.recording(10, seconds: 4)
    let spoken = try fixture.speech(10, length: 4, segment: tape)
    let database = fixture.context.database
    let now = fixture.start.addingTimeInterval(20)
    let log = WantedLog()
    let saves = TimelineFrameSaves()

    saves.timelineOpened(
        [spoken],
        ranges: { await SpokenFrameRanges.load($0, now: now, database: database) },
        isShowing: { false },
        save: SpokenFrameRanges.rechecked([spoken], database: database, now: { now }) {
            log.add($0, $1)
        }
    )
    try await Task.sleep(for: .milliseconds(100))

    #expect(log.ranges.isEmpty)
}

@Test func onlyRecentWholeUnchangedSpeechWithNoAwayCountsAsSpoken() {
    let recent = said(10, 14)
    #expect(speech([recent], now: 20) == [at(10)...at(14)])
    #expect(
        speech([said(10, 14), said(13, 18, id: 2), said(30, 31, id: 3)], now: 40)
            == [at(10)...at(18), at(30)...at(31)]
    )
    #expect(speech([recent], now: 14 + TimelineEvidence.recentLimit - 1) == [at(10)...at(14)])

    #expect(speech([], now: 20).isEmpty)
    #expect(speech([recent], now: 14 + TimelineEvidence.recentLimit).isEmpty)
    #expect(speech([recent], now: 13).isEmpty)
    #expect(speech([said(10, 10)], now: 20).isEmpty)
    #expect(speech([said(10, 9)], now: 20).isEmpty)
    #expect(speech([recent, said(-400, -398, id: 2)], now: 20).isEmpty)
    #expect(speech([recent, shown(12)], now: 20).isEmpty)
    #expect(speech([shown(12)], now: 20).isEmpty)

    #expect(speech([recent], now: 20, stored: { _ in nil }).isEmpty)
    #expect(speech([recent], now: 20, stored: { _ in said(10, 15).source }).isEmpty)
    #expect(speech([recent], now: 20, stored: { _ in shown(10).source }).isEmpty)
    var renamed = recent
    if case .audio(var record) = renamed.source {
        record.text = "Other words"
        renamed = SearchItem(source: .audio(record), snippet: "", score: 1, foundBy: [])
    }
    #expect(speech([recent], now: 20, stored: { _ in renamed.source }).isEmpty)

    let crossing = DateInterval(start: at(16), end: at(17))
    let earlier = DateInterval(start: at(2), end: at(5))
    #expect(speech([recent], now: 20, away: [crossing]).isEmpty)
    #expect(speech([recent], now: 20, away: [earlier]) == [at(10)...at(14)])
}

@Test func onlySelectionsMadeEntirelyOfSpeechTakeTheSpokenPath() {
    #expect(SpokenFrameRanges.isSpeechOnly([said(10, 14), said(20, 22, id: 2)]))
    #expect(!SpokenFrameRanges.isSpeechOnly([]))
    #expect(!SpokenFrameRanges.isSpeechOnly([shown(0)]))
    #expect(!SpokenFrameRanges.isSpeechOnly([said(10, 14), shown(0)]))
}
