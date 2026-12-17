import Foundation
import RecallCore
import RecallKit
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

@Test func detailNeighborsOmitTheSelectedTranscriptAfterSpeakerCorrection() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    let results = try await fixture.search.results(.init(query: "planning"))
    let item = try #require(results.items.first)
    guard case .audio(var selected) = item.source else {
        Issue.record("Expected a transcript search result")
        return
    }
    try #require(selected.id != nil)
    let store = fixture.context.database.transcripts
    let other = try store.insert(selected)
    selected.speaker = "Speaker 2"
    try store.updateSpeakers(of: [selected])

    let snapshot = try await MomentDetailSnapshot.load(item: item, context: fixture.context)
    try #require(snapshot.transcripts.contains(selected))
    #expect(snapshot.selectedTranscript == selected)
    #expect(snapshot.nearbyTranscripts(for: item) == [other])
}

@Test func detailNeighborsKeepNewSpeechWhenAStoredIDIsReused() {
    let selected = TranscriptRecord(
        id: 7,
        stream: .mic,
        startedAt: detailTime,
        endedAt: detailTime.addingTimeInterval(1),
        text: "Map"
    )
    var replacement = selected
    replacement.text = "New discussion"
    let snapshot = MomentDetailSnapshot(moments: [], transcripts: [replacement])
    let item = SearchItem(source: .audio(selected), snippet: "Map", score: 1, foundBy: [.keyword])
    #expect(snapshot.nearbyTranscripts(for: item) == [replacement])
}

@Test func detailNeighborsWithoutIDsUseRecordEquality() {
    let selected = TranscriptRecord(
        stream: .mic,
        startedAt: detailTime,
        endedAt: detailTime.addingTimeInterval(1),
        text: "Map"
    )
    var other = selected
    other.stream = .system
    let snapshot = MomentDetailSnapshot(moments: [], transcripts: [selected, other])
    let item = SearchItem(source: .audio(selected), snippet: "Map", score: 1, foundBy: [.keyword])
    #expect(snapshot.nearbyTranscripts(for: item) == [other])
}

@MainActor @Test func detailRejectsDeletedSpeechAndAReusedTranscriptID() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    try fixture.audio(20, speaker: "Speaker 2")
    let results = try await fixture.search.results(.init(query: "planning", mode: .keyword))
    let item = try #require(results.items.first { $0.time > fixture.start })
    let neighbor = try #require(results.items.first { $0.time == fixture.start })
    guard case .audio(let record) = item.source else {
        Issue.record("Expected a transcript search result")
        return
    }
    let store = fixture.context.database.transcripts
    let model = MomentDetailModel()
    try #require(try store.delete(from: record.startedAt, to: record.endedAt) == 1)
    await model.load(item: item, context: fixture.context)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.message != nil)

    var replacement = record
    replacement.text = "A different discussion"
    let saved = try store.insert(replacement)
    try #require(saved.id == record.id)
    await model.load(item: item, context: fixture.context)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.message != nil)

    await model.load(item: neighbor, context: fixture.context)
    #expect(model.canShowDetails)
    #expect(model.message == nil)
}

@MainActor @Test func detailKeepsUnlinkedSpeechWithoutPlayingAReplacement() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let store = database.transcripts
    let start = fixture.start
    let end = start.addingTimeInterval(5)
    func audio(_ file: String) throws -> Int64 {
        let segment = AudioSegment(
            stream: .mic,
            file: file,
            startedAt: start,
            endedAt: end,
            bytes: 0
        )
        return try #require(try database.audioSegments.insert(segment).id)
    }
    let first = try audio("first")
    let record = try store.insert(
        TranscriptRecord(
            audioSegmentID: first,
            stream: .mic,
            startedAt: start,
            endedAt: end,
            speaker: "Speaker 1",
            text: "Meeting notes"
        )
    )
    let item = SearchItem(source: .audio(record), snippet: "Meeting", score: 1, foundBy: [.keyword])
    var corrected = record
    corrected.speaker = nil
    try #require(try store.updateSpeakers(of: [corrected]) == 1)
    #expect(
        try await MomentDetailSnapshot.audioSelection(for: record, database: database).segment?.id
            == first
    )
    try #require(try database.audioSegments.delete(id: first) != nil)
    try #require(try audio("reused") == first)
    #expect(
        try await MomentDetailSnapshot.audioSelection(for: record, database: database).segment
            == nil
    )
    let second = try audio("second")

    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context)
    let snapshot = try #require(model.snapshot)
    corrected.audioSegmentID = nil
    #expect(snapshot.selectedTranscript == corrected)
    #expect(snapshot.nearbyTranscripts(for: item).isEmpty)
    #expect(model.canShowDetails)
    #expect(model.audioRange == nil)

    try #require(try store.delete(from: start, to: end) == 1)
    var replacement = record
    replacement.audioSegmentID = second
    try #require(try store.insert(replacement).id == record.id)
    await model.load(item: item, context: fixture.context)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
}
