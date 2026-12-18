import Foundation
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage
import Testing

@testable import RecallApp

private final class SaveLog: @unchecked Sendable {
    typealias Entry = (ranges: [ClosedRange<Date>], isWanted: @Sendable () async -> Bool)

    private let lock = NSLock()
    private var saved: [Entry] = []

    var entries: [Entry] { lock.withLock { saved } }

    func add(_ ranges: [ClosedRange<Date>], _ isWanted: @escaping @Sendable () async -> Bool) {
        lock.withLock { saved.append((ranges, isWanted)) }
    }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let allowance = SegmentSaver.momentLinkAllowance

private func at(_ offset: TimeInterval) -> Date { start.addingTimeInterval(offset) }

private func screen(_ offset: TimeInterval, updated: TimeInterval? = nil) -> SearchItem {
    SearchItem(
        source: .screen(
            Moment(
                timestamp: at(offset),
                appName: "Notes",
                bundleID: "test.Notes",
                windowTitle: "Synthetic",
                text: "Synthetic planning notes",
                source: .accessibility,
                updatedAt: updated.map(at)
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

private func speech(_ offset: TimeInterval) -> SearchItem {
    SearchItem(
        source: .audio(
            TranscriptRecord(
                audioSegmentID: nil,
                stream: .mic,
                startedAt: at(offset),
                endedAt: at(offset + 2),
                speaker: "Speaker 1",
                text: "Synthetic speech"
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
}

private func waitForEntries(_ count: Int, in log: SaveLog) async throws {
    for _ in 0..<500 where log.entries.count < count {
        try await Task.sleep(for: .milliseconds(10))
    }
}

private let wholeHour: TimelineFrameSaves.Ranges = { _ in [at(0)...at(3_600)] }

@Test func theNewestMomentReachesOnlyAsFarAsAFrameCanStillLinkToIt() {
    let ranges = TimelineFrameRanges.ranges(of: [speech(0), screen(40, updated: 70)]) { _ in nil }

    #expect(ranges == [at(40 - allowance)...at(70 + MomentStore.onScreenLimit - allowance)])
    #expect(TimelineFrameRanges.ranges(of: [speech(0)]) { _ in nil }.isEmpty)
}

@Test func anOlderMomentStopsWhereTheNextMomentTakesOverTheFrames() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let older = try fixture.moment(0)
    let newer = try fixture.moment(100)
    let database = fixture.context.database

    let ranges = await TimelineFrameRanges.load([older], database: database)
    let lower = fixture.start.addingTimeInterval(-allowance)
    let upper = fixture.start.addingTimeInterval(100 - allowance - 0.001)
    #expect(ranges == [lower...upper])

    let linked = try database.moments.rowID(atOrBefore: upper.addingTimeInterval(allowance))
    let taken = try database.moments.rowID(atOrBefore: fixture.start.addingTimeInterval(100))
    guard case .screen(let first) = older.source, case .screen(let second) = newer.source else {
        Issue.record("expected screen moments")
        return
    }
    let olderRow = try database.moments.rowID(for: first.id)
    let newerRow = try database.moments.rowID(for: second.id)
    #expect(olderRow != nil)
    #expect(linked == olderRow)
    #expect(taken == newerRow)

    let both = await TimelineFrameRanges.load([older, newer], database: database)
    #expect(both.count == 2)
    #expect(both.last?.lowerBound == fixture.start.addingTimeInterval(100 - allowance))
}

@MainActor
@Test func openingATimelineAsksOnceForItsOwnFrames() async throws {
    let saves = TimelineFrameSaves()
    let log = SaveLog()

    saves.timelineOpened(
        [screen(40)],
        ranges: wholeHour,
        isShowing: { true },
        save: { log.add($0, $1) }
    )
    try await waitForEntries(1, in: log)

    let entry = try #require(log.entries.first)
    #expect(log.entries.count == 1)
    #expect(entry.ranges == [at(0)...at(3_600)])
    #expect(await entry.isWanted())
}

@MainActor
@Test func aTimelineWithNoFramesToLinkAsksForNothing() async throws {
    let saves = TimelineFrameSaves()
    let log = SaveLog()

    saves.timelineOpened(
        [speech(0)],
        ranges: { _ in [] },
        isShowing: { true },
        save: { log.add($0, $1) }
    )
    try await Task.sleep(for: .milliseconds(100))

    #expect(log.entries.isEmpty)
}

@MainActor
@Test func aTimelineThatIsGoneBeforeTheRangesAreReadAsksForNothing() async throws {
    let saves = TimelineFrameSaves()
    let log = SaveLog()

    saves.timelineOpened(
        [screen(40)],
        ranges: wholeHour,
        isShowing: { false },
        save: { log.add($0, $1) }
    )
    try await Task.sleep(for: .milliseconds(100))

    #expect(log.entries.isEmpty)
}

@MainActor
@Test func aSecondOpenOrAClosedTimelineWithdrawsTheEarlierRequest() async throws {
    let saves = TimelineFrameSaves()
    let log = SaveLog()
    var showing = true

    saves.timelineOpened(
        [screen(40)],
        ranges: wholeHour,
        isShowing: { showing },
        save: { log.add($0, $1) }
    )
    try await waitForEntries(1, in: log)
    saves.timelineOpened(
        [screen(90)],
        ranges: wholeHour,
        isShowing: { showing },
        save: { log.add($0, $1) }
    )
    try await waitForEntries(2, in: log)

    try #require(log.entries.count == 2)
    let first = log.entries[0].isWanted
    let second = log.entries[1].isWanted
    #expect(await !first())
    #expect(await second())

    showing = false
    #expect(await !second())

    showing = true
    saves.timelineOpened(
        [speech(0)],
        ranges: { _ in [] },
        isShowing: { true },
        save: { log.add($0, $1) }
    )
    #expect(await !second())
}
