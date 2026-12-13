import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp

private let detailTime = Date(timeIntervalSince1970: 1_700_000_000)

private func detailFrame(_ offset: TimeInterval, display: UInt32 = 1) -> FrameRecord {
    FrameRecord(
        capturedAt: detailTime.addingTimeInterval(offset),
        displayID: display,
        videoSegmentID: 1,
        offsetMilliseconds: Int(offset * 1000)
    )
}

@Test func detailPreviewDoesNotCrossRecordingGaps() {
    let frames = [-80.0, -70, 0, 10, 20, 90].map { detailFrame($0) }
    let visible = MomentDetailTimeline.frames(frames, near: detailTime)
    #expect(visible.map { $0.capturedAt.timeIntervalSince(detailTime) } == [0, 10, 20])
}

@Test func detailPreviewRejectsStaleFrames() {
    #expect(
        MomentDetailTimeline.frames([detailFrame(-60), detailFrame(60)], near: detailTime).isEmpty
    )
    #expect(MomentDetailTimeline.frames([], near: detailTime).isEmpty)
}

@Test func detailPreviewKeepsOneDisplayAndChronologicalFrames() {
    let visible = MomentDetailTimeline.frames(
        [detailFrame(10), detailFrame(5, display: 2), detailFrame(0)],
        near: detailTime
    )
    #expect(visible.map(\.displayID) == [1, 1])
    #expect(visible.map { $0.capturedAt.timeIntervalSince(detailTime) } == [0, 10])
}

@Test func matchingAudioIsLimitedToItsTranscriptAndAvailableDuration() {
    let segment = AudioSegment(
        id: 7,
        stream: .mic,
        file: "unused",
        startedAt: detailTime,
        endedAt: detailTime.addingTimeInterval(30),
        bytes: 0
    )
    let record = TranscriptRecord(
        audioSegmentID: 7,
        stream: .mic,
        startedAt: detailTime.addingTimeInterval(10),
        endedAt: detailTime.addingTimeInterval(25),
        text: "Matching words"
    )
    #expect(
        MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 20) == 10...20
    )
    #expect(
        MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 30) == 10...25
    )
}

@Test func matchingAudioRejectsAnUnrelatedSegmentOrMissingRange() {
    let segment = AudioSegment(
        id: 7,
        stream: .mic,
        file: "unused",
        startedAt: detailTime,
        endedAt: detailTime.addingTimeInterval(30),
        bytes: 0
    )
    var record = TranscriptRecord(
        audioSegmentID: 8,
        stream: .mic,
        startedAt: detailTime,
        endedAt: detailTime.addingTimeInterval(10),
        text: "Matching words"
    )
    #expect(MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 30) == nil)
    record.audioSegmentID = 7
    record.stream = .system
    #expect(MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 30) == nil)
    record.stream = .mic
    record.startedAt = detailTime.addingTimeInterval(60)
    record.endedAt = detailTime.addingTimeInterval(65)
    #expect(MomentDetailTimeline.audioRange(record: record, segment: segment, duration: 90) == nil)
}

@MainActor @Test func detailAudioSeekingClampsAndDismissalClearsMedia() {
    let model = MomentDetailModel()
    model.audioRange = 10...20
    model.seek(to: 5)
    #expect(model.position == 10)
    model.seek(to: 25)
    #expect(model.position == 20)
    model.stop()
    #expect(model.audioRange == nil)
    #expect(model.playing == false)
    #expect(model.image == nil)
    #expect(model.snapshot == nil)
}
