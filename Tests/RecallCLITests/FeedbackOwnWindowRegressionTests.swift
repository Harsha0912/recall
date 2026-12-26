import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallCLI

private struct OneFrameStore: FeedbackStore {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let bundleID: String

    var frame: FrameRecord {
        FrameRecord(
            id: 3,
            capturedAt: start + 10,
            displayID: 1,
            videoSegmentID: 2,
            offsetMilliseconds: 10_000,
            momentRowID: 1
        )
    }

    private var shown: Moment {
        Moment(
            id: UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)),
            timestamp: start,
            appName: "Fixture",
            bundleID: bundleID,
            windowTitle: "Quick Search",
            text: "made-up results",
            source: .accessibility,
            updatedAt: start + 20
        )
    }

    func audioClips(from start: Date, to end: Date) throws -> [AudioSegment] { [] }
    func audioClip(id: Int64) throws -> AudioSegment? { nil }
    func speech(from start: Date, to end: Date) throws -> [TranscriptRecord] { [] }
    func frames(from start: Date, to end: Date) throws -> [FrameRecord] { [frame] }
    func moment(rowID: Int64) throws -> Moment? { shown }
    func moments(from start: Date, to end: Date) throws -> [Moment] { [shown] }
    func image(of frame: FrameRecord) async throws -> CGImage { throw Withheld.unreadable }

    func videoSegment(id: Int64) throws -> VideoSegment? {
        VideoSegment(
            id: id,
            displayID: 1,
            file: "media/video/fixture.mp4.enc",
            startedAt: start,
            endedAt: start + 60,
            bytes: 10,
            width: 640,
            height: 400
        )
    }
}

private func verdict(on bundleID: String) throws -> Result<String, Withheld> {
    let store = OneFrameStore(bundleID: bundleID)
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("feedback-own-window-tests")
    let policy = FeedbackPolicy(config: RecallConfig(dataDirectory: folder))
    return try FeedbackReview.check(store.frame, store: store, policy: policy).map(\.bundleID)
}

@Test(arguments: [OwnApp.bundleID, OwnApp.bundleID.uppercased()])
func aFeedbackPreviewNeverShowsRecallsOwnWindow(bundleID: String) throws {
    #expect(try verdict(on: "test.fixture.editor") == .success("test.fixture.editor"))
    #expect(try verdict(on: bundleID) == .failure(.hiddenFromAI))
}
