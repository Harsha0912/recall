import Foundation
import RecallCore
import RecallScreen
import RecallStorage
import Testing

@testable import RecallKit

private func longWindow(
    _ rows: Range<Int>,
    title: String,
    at seconds: TimeInterval
) -> ScreenSnapshot {
    let text = rows.map { "row \($0) of what the program printed" }.joined(separator: "\n")
    var snapshot = makeSnapshot(text, title: title, at: 1_800_000_000 + seconds)
    snapshot.isNewestPart = true
    return snapshot
}

@Test(arguments: [2, 3])
func aPauseLateInAReadAlsoForgetsTheLongWindow(allowed: Int) throws {
    let (_, store) = try makePipeline([])
    let provider = FakeSnapshotProvider([longWindow(0..<1_000, title: "Build", at: 0)])
    let pipeline = CapturePipeline(provider: provider, store: store, exclusions: .defaults)
    var asks = 0
    pipeline.maySave = {
        asks += 1
        return asks <= allowed
    }
    #expect(try pipeline.captureOnce() == .nothingOnScreen)
    #expect(asks > allowed)
    #expect(provider.forgetCount == 1)
    #expect(try store.count() == 0)
}

@Test func anotherLongWindowWithTheSameRowsIsSavedInFull() throws {
    let (pipeline, store) = try makePipeline([
        longWindow(0..<1_000, title: "First build", at: 0),
        longWindow(5..<1_005, title: "Second build", at: 90),
    ])
    for _ in 0..<2 { try pipeline.captureOnce() }
    let saved = try store.recentMoments(from: .distantPast, to: .distantFuture, limit: 10)
        .sorted { $0.timestamp < $1.timestamp }
    #expect(saved.map(\.windowTitle) == ["First build", "Second build"])
    #expect(saved.map { $0.text.split(separator: "\n").count } == [1_000, 1_000])
}
