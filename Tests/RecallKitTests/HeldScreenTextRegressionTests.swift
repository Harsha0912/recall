import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing
import os

@testable import RecallKit

private func holdingPipeline(
    _ provider: any ScreenSnapshotProvider
) throws -> (CapturePipeline, MomentStore) {
    let (_, store) = try makePipeline([])
    let pipeline = CapturePipeline(
        provider: provider,
        store: store,
        exclusions: .defaults,
        shortestUpdateGap: 30
    )
    return (pipeline, store)
}

private func clockTime(_ seconds: Double) -> Date {
    Date(timeIntervalSinceReferenceDate: (800_000_000.0 + seconds).nextUp)
}

private func snapshot(_ text: String, title: String = "Draft", atClock seconds: Double)
    -> ScreenSnapshot
{
    var next = makeSnapshot(text, title: title)
    next.capturedAt = clockTime(seconds)
    return next
}

@Test func aPageKeepsGrowingWhenItsTimesAreFinerThanTheSavedOnes() throws {
    let time = clockTime(0)
    try #require(Date(timeIntervalSince1970: time.timeIntervalSince1970) != time)
    let (pipeline, store) = try makePipeline([
        snapshot("draft", atClock: 0),
        snapshot("draft continues", atClock: 2),
        snapshot("draft continues further", atClock: 4),
    ])

    try pipeline.captureOnce()
    #expect(savedText(try pipeline.captureOnce()) == "draft continues")
    #expect(savedText(try pipeline.captureOnce()) == "draft continues further")
    #expect(try store.count() == 1)
    #expect(try store.search("further").count == 1)
}

@Test func heldTextIsSavedWhenItsTimesAreFinerThanTheSavedOnes() throws {
    let (pipeline, store) = try holdingPipeline(
        FakeSnapshotProvider([
            snapshot("draft", atClock: 0),
            snapshot("draft continues", atClock: 2),
            snapshot("something else", title: "Other", atClock: 4),
        ])
    )

    try pipeline.captureOnce()
    #expect(try pipeline.captureOnce() == .held)
    try pipeline.captureOnce()

    #expect(try store.search("continues").count == 1)
    #expect(try store.count() == 2)
}

@Test func anAnsweredDeleteRequestDoesNotDropTextHeldLater() async throws {
    let (pipeline, store) = try holdingPipeline(
        FakeSnapshotProvider([
            makeSnapshot("draft", at: 0),
            makeSnapshot("draft continues", at: 2),
        ])
    )
    let source = ScreenTextSource(pipeline: pipeline, interval: 2, isTrusted: { true })
    let request = Date(timeIntervalSince1970: 1_000)
    await source.apply(RecordingState(discardBuffersRequestedAt: request))
    await source.tick()
    await source.tick()
    #expect(try store.count() == 1)
    #expect(try store.search("continues").isEmpty)

    await source.apply(RecordingState(paused: true, discardBuffersRequestedAt: request))

    #expect(try store.search("continues").count == 1)
}

enum ReadingEnd: CaseIterable, Sendable {
    case nothingInFront, recallInFront, emptyWindow, readError, noAccess
}

private final class EndingProvider: ScreenSnapshotProvider {
    private let end: ReadingEnd
    private var reads = 0

    init(_ end: ReadingEnd) { self.end = end }

    func snapshot() throws -> ScreenSnapshot? {
        reads += 1
        if reads == 1 { return makeSnapshot("draft", at: 0) }
        if reads == 2 { return makeSnapshot("draft continues", at: 2) }
        switch end {
        case .nothingInFront, .noAccess: return nil
        case .recallInFront:
            return makeSnapshot(
                "generated",
                app: OwnApp.name,
                bundleID: OwnApp.bundleID,
                title: "Timeline",
                at: 4
            )
        case .emptyWindow: return makeSnapshot("", title: "", at: 4)
        case .readError: throw CocoaError(.fileReadUnknown)
        }
    }
}

@Test(arguments: ReadingEnd.allCases)
func heldTextIsSavedOnceThereIsNothingMoreToRead(end: ReadingEnd) async throws {
    let (pipeline, store) = try holdingPipeline(EndingProvider(end))
    let hasAccess = OSAllocatedUnfairLock(initialState: true)
    let source = ScreenTextSource(
        pipeline: pipeline,
        interval: 2,
        isTrusted: { hasAccess.withLock { $0 } }
    )
    await source.tick()
    await source.tick()
    #expect(try store.count() == 1)
    #expect(try store.search("continues").isEmpty)

    if end == .noAccess { hasAccess.withLock { $0 = false } }
    await source.tick()

    #expect(try store.search("continues").count == 1)
    #expect(try store.count() == 1)
}

@Test func growthIsSavedAtOnceAfterTheClockMovedBack() throws {
    let (pipeline, store) = try holdingPipeline(
        FakeSnapshotProvider([
            makeSnapshot("draft", at: 1_000),
            makeSnapshot("draft continues", at: 400),
        ])
    )

    try pipeline.captureOnce()
    let second = try pipeline.captureOnce()

    #expect(savedText(second) == "draft continues")
    #expect(try store.search("continues").count == 1)
}

@Test func aLongWindowThatScrollsWithoutNewLinesAddsNoEmptyPage() throws {
    let lines = (0..<300).map {
        "reply \($0) zeta\($0)" + String(repeating: " lorem", count: 11)
    }
    let whole = lines.joined(separator: "\n")
    try #require(whole.count > 20_000)
    let (pipeline, store) = try makePipeline([
        makeSnapshot(whole, title: "Chat", at: 0),
        makeSnapshot(lines.dropFirst().joined(separator: "\n"), title: "Chat", at: 2),
    ])

    try pipeline.captureOnce()
    let second = try pipeline.captureOnce()

    #expect(savedText(second)?.isEmpty == false)
    #expect(try store.count() == 1)
    #expect(try store.search("zeta0").count == 1)
}
