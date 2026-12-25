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

private func openingOffset(_ frames: [FrameRecord]) -> TimeInterval? {
    let visible = MomentDetailTimeline.frames(frames, near: detailTime)
    return MomentDetailTimeline.opening(in: visible, at: detailTime).map {
        visible[$0].capturedAt.timeIntervalSince(detailTime)
    }
}

@Test func aMomentOpensWithItsOwnPictureAfterAQuickPageChange() {
    #expect(openingOffset([detailFrame(-1), detailFrame(2), detailFrame(4)]) == 2)
    #expect(openingOffset([detailFrame(-1), detailFrame(5)]) == 5)
}

@Test func aMomentOpensOnTheNearestPicturesDisplayWhenAnotherIsFirstAfterIt() {
    let frames = [
        detailFrame(-0.5), detailFrame(1, display: 2), detailFrame(2), detailFrame(3, display: 2),
    ]
    #expect(openingOffset(frames) == 2)
    #expect(MomentDetailTimeline.opening(in: frames, at: detailTime) == 2)
}

@Test func aMomentOpensWithTheNearestPictureWhenNoneComesSoonAfterIt() {
    #expect(openingOffset([detailFrame(-1), detailFrame(20)]) == -1)
    #expect(openingOffset([detailFrame(-1), detailFrame(5.5)]) == -1)
    #expect(openingOffset([detailFrame(-8), detailFrame(7)]) == 7)
    #expect(openingOffset([detailFrame(-1)]) == -1)
    #expect(openingOffset([detailFrame(-40), detailFrame(40)]) == nil)
}

@Test func aPictureCloseBeforeTheNextPageCountsOnlyWhileThisPageWasStillRead() {
    let frames = [detailFrame(-1), detailFrame(3)]
    func opening(seenUntil: TimeInterval? = nil, next: TimeInterval) -> Int? {
        MomentDetailTimeline.opening(
            in: frames,
            at: detailTime,
            seenUntil: seenUntil.map { detailTime.addingTimeInterval($0) },
            next: detailTime.addingTimeInterval(next)
        )
    }
    #expect(opening(next: 5.5) == 0)
    #expect(opening(next: 12.5) == 0)
    #expect(opening(next: 13) == 1)
    #expect(opening(seenUntil: 2, next: 5.5) == 0)
    #expect(opening(seenUntil: 3, next: 5.5) == 1)
    #expect(opening(next: 0) == 0)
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
    #expect(!TimelineEvidence.isSaved(item.source, database: fixture.context.database))
    #expect(TimelineEvidence.isSaved(.audio(saved), database: fixture.context.database))
    let around = try await TimelineEvidence.surroundings(of: item, context: fixture.context)
    #expect(around.contains { $0.source == item.source })
    #expect(!around.contains { $0.source == .audio(saved) })
    let timeline = try await TimelineEvidence.load(items: around, context: fixture.context)
    #expect(timeline.unavailable.contains { $0.reason == .changed })
    #expect(!timeline.lines.contains { $0.text == saved.text || $0.start == record.startedAt })
    await model.load(item: item, context: fixture.context)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.message != nil)

    await model.load(item: neighbor, context: fixture.context)
    #expect(model.canShowDetails)
    #expect(model.message == nil)
}

@MainActor @Test func detailRejectsADeletedScreen() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0)
    let results = try await fixture.search.results(.init(query: "planning", mode: .keyword))
    let item = try #require(results.items.first)
    try fixture.context.database.moments.delete(
        from: item.time,
        to: item.time.addingTimeInterval(1)
    )
    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context)
    #expect(!model.canShowDetails)
    #expect(model.snapshot == nil)
    #expect(model.message == "This moment is no longer available.")
}

@MainActor @Test(arguments: [false, true])
func anOpenDetailClearsWhenItsMomentGoes(speech: Bool) async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    if speech { try fixture.audio(0) } else { try fixture.screen(0) }
    let request = SearchRequest(query: "planning", mode: .keyword)
    let item = try #require(try await fixture.search.results(request).items.first)
    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context, request: request)
    try #require(model.canShowDetails && !model.matches.stops.isEmpty)
    model.audioRange = 0...5
    await model.recheck(item: item, context: fixture.context)
    #expect(model.canShowDetails)

    let watch = Task {
        await model.watch(item: item, context: fixture.context, every: .milliseconds(5))
    }
    defer { watch.cancel() }
    _ = try fixture.context.database.deleteRecords(
        from: item.time,
        to: item.time.addingTimeInterval(1)
    )
    for _ in 0..<2_000 where model.message == nil {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(model.message == "This moment is no longer available.")
    #expect(!model.canShowDetails)
    #expect(!model.loading)
    #expect(model.snapshot == nil)
    #expect(model.image == nil)
    #expect(model.audioRange == nil)
    #expect(model.matches.stops.isEmpty)
}

@MainActor @Test func anOpenDetailDropsNeighborsThatGo() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.audio(0)
    try fixture.screen(30)
    try fixture.audio(40, speaker: "Speaker 2")
    try fixture.screen(-30, text: "Garden notes")
    let results = try await fixture.search.results(.init(query: "planning", mode: .keyword))
    let item = try #require(results.items.first { $0.time == fixture.start })
    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context)
    try #require(model.snapshot?.moments.count == 2)
    try #require(model.snapshot?.nearbyTranscripts(for: item).count == 1)

    _ = try fixture.context.database.deleteRecords(
        from: fixture.start.addingTimeInterval(20),
        to: fixture.start.addingTimeInterval(60)
    )
    await model.recheck(item: item, context: fixture.context)

    #expect(model.canShowDetails)
    #expect(model.snapshot?.moments.map(\.text) == ["Garden notes"])
    #expect(model.snapshot?.nearbyTranscripts(for: item).isEmpty == true)
}
