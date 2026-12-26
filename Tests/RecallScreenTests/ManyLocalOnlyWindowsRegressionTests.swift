import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

@Test func aLocalOnlyVideoWithManyUnreadWindowsIsStillSaved() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let gate = EncoderGate()
    gate.open()
    var frame = squareFrame(x: 0, at: 0)
    frame.visibility = .localOnly(windowIDs: Set(1...20))
    let open = try OpenSegment(
        startingWith: frame,
        localOnly: true,
        session: CaptureSessionID(),
        makeEncoder: { HoldingEncoder(width: $0, height: $1, gate: gate) }
    )
    try #require(try await open.append(frame))
    let closed = try await open.finish(at: moment(5))
    let evidence = try #require(open.evidence(endingAt: closed.endedAt))
    let first: [UInt32] = Array(1...16)
    #expect(evidence.slots.map(\.affectedWindows) == [first])

    let saver = SegmentSaver(
        database: test.context.database,
        mediaFiles: test.context.mediaFiles
    )
    #expect(throws: Never.self) { try saver.save(closed, evidence: evidence) }
    let reader = CoverageReader(
        database: test.context.database,
        files: test.context.mediaFiles
    )
    let kept = try reader.localOnlyFrames(from: .distantPast, to: .distantFuture)
    #expect(kept.map(\.offsetMilliseconds) == [0])
}
