import Foundation
import RecallCore
import Testing
import os

@testable import RecallScreen

@Test func theCaptureIsToldToRefusePicturesThatArriveDuringAPause() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let isBlocked = OSAllocatedUnfairLock(initialState: false)
    let source = FakeFrameSource()
    let recorder = FrameRecorder(
        context: test.context,
        source: source,
        frontWindow: FakeFrontWindow(),
        segmentDuration: 300,
        now: { moment(100) },
        makeEncoder: nil,
        displaysAwake: { true },
        isAway: { isBlocked.withLock { $0 } },
        videoSpace: VideoSpace(interval: .seconds(600), available: { _ in 100_000_000_000 })
    )
    try await recorder.start()
    let settings = try #require(await source.settings)
    #expect(!settings.arrival.isBlocked())

    isBlocked.withLock { $0 = true }
    #expect(settings.arrival.isBlocked())

    isBlocked.withLock { $0 = false }
    #expect(!settings.arrival.isBlocked())
    await recorder.stop()
}
