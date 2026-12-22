import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@Test func timelineLoadsOnlyTheSelectedRecordsInRecordedOrder() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 10)
    let lines = try (0..<5).map {
        try fixture.speech(TimeInterval($0) * 2, segment: tape, text: "Line \($0)")
    }
    let shot = try fixture.moment(30, text: "Budget table")

    let evidence = try await TimelineEvidence.load(
        items: [shot, lines[3], lines[0]],
        context: fixture.context
    )

    #expect(evidence.lines.map(\.text) == ["Line 0", "Line 3", "Budget table"])
    #expect(evidence.selection.stretches.count == 3)
    #expect(evidence.selection.skipped(before: 1) == 4)
    #expect(evidence.unavailable.isEmpty)
    let first = try timelineSource(lines[0])
    let fourth = try timelineSource(lines[3])
    #expect(Set(evidence.speech.keys) == [first, fourth])
    #expect(evidence.speech[first]?.range == 0...2)
    #expect(evidence.speech[fourth]?.range == 6...8)
    #expect(evidence.speech[first]?.segment == tape)
}

@Test func timelineWithholdsChangedDeletedAndUnidentifiedRecords() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let kept = try fixture.speech(0, text: "Kept words")
    let renamed = try fixture.speech(10, text: "Renamed words")
    let erased = try fixture.speech(20, text: "Erased words")
    let grown = try fixture.moment(30, text: "Grown text")
    let unsaved = SearchItem(
        source: .audio(
            TranscriptRecord(
                stream: .system,
                startedAt: fixture.start.addingTimeInterval(40),
                endedAt: fixture.start.addingTimeInterval(42),
                text: "Unsaved words"
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
    guard case .audio(var record) = renamed.source, case .screen(var moment) = grown.source else {
        Issue.record("Expected one transcript and one screen moment")
        return
    }
    record.speaker = "Speaker 2"
    #expect(try database.transcripts.updateSpeakers(of: [record]) == 1)
    try database.transcripts.delete(
        from: fixture.start.addingTimeInterval(20),
        to: fixture.start.addingTimeInterval(22)
    )
    moment.text += "\nOne more line"
    moment.updatedAt = fixture.start.addingTimeInterval(35)
    try database.moments.update(moment)

    let evidence = try await TimelineEvidence.load(
        items: [grown, erased, renamed, kept, unsaved],
        context: fixture.context
    )

    #expect(evidence.lines.map(\.text) == ["Kept words"])
    #expect(evidence.selection.periods.map(\.source) == [try timelineSource(kept)])
    #expect(evidence.unavailable.map(\.reason) == [.unsupported, .changed, .deleted, .changed])
    #expect(evidence.unavailable.map(\.track) == [.system, .screen, .microphone, .microphone])
    #expect(evidence.frames.count == 1)
}

@Test func timelineFramesBelongOnlyToTheSelectedScreenMoments() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let first = try fixture.moment(0, app: "Notes")
    let second = try fixture.moment(10, app: "Slides")
    _ = try fixture.moment(20, app: "Mail")
    let long = try fixture.moment(40, updated: 46, app: "Sheet")
    try fixture.frameRows([-5])
    try fixture.frameRows([1, 5, 9, 12, 15, 21, 23.5, 26])
    try fixture.frameRows([41, 44, 47, 50])
    try fixture.frameRows([21.5], display: 2)
    let spoken = try fixture.speech(21, length: 4)
    let early = try fixture.speech(-6, length: 2)

    func offsets(_ items: [SearchItem]) async throws -> [[TimeInterval]] {
        try await TimelineEvidence.load(items: items, context: context).frames.map { frames in
            frames.map { $0.record.capturedAt.timeIntervalSince(fixture.start) }
        }
    }
    func owners(_ item: SearchItem) async throws -> Set<UUID> {
        Set(
            try await TimelineEvidence.load(items: [item], context: context).frames.joined().map(
                \.momentID
            )
        )
    }
    guard case .screen(let slides) = second.source, case .screen(let notes) = first.source else {
        Issue.record("Expected screen moments")
        return
    }

    #expect(try await offsets([second]) == [[9]])
    #expect(try await owners(second) == [slides.id])
    #expect(try await offsets([first]) == [[1]])
    #expect(try await owners(first) == [notes.id])
    #expect(try await offsets([long]) == [[41, 44]])
    #expect(try await offsets([spoken]) == [[]])
    #expect(try await offsets([early]) == [[]])
    #expect(try await offsets([spoken, second]) == [[9], []])
    #expect(try await offsets([long, first]) == [[1], [41, 44]])

    let evidence = try await TimelineEvidence.load(items: [long], context: context)
    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(0) == 41)
    #expect(shown(2) == 41)
    #expect(shown(4.5) == 44)
    #expect(shown(6) == 44)

    try context.database.moments.delete(
        from: fixture.start.addingTimeInterval(20),
        to: fixture.start.addingTimeInterval(20.5)
    )
    #expect(try await offsets([spoken]) == [[]])
}

@Test(arguments: [UInt32(1), 2])
func selectedTimelineFollowsTheDisplayAcrossTouchingMoments(firstDisplay: UInt32) async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let notes = try fixture.moment(10, updated: 20, app: "Notes")
    let slides = try fixture.moment(20, updated: 30, app: "Slides")
    let secondDisplay = 3 - firstDisplay
    try fixture.frameRows([11, 14], display: firstDisplay)
    try fixture.frameRows([21, 24], display: secondDisplay)

    let evidence = try await TimelineEvidence.load(
        items: [slides, notes],
        context: fixture.context
    )
    #expect(evidence.selection.stretches.count == 1)
    for offset: TimeInterval in [4, 10, 14, 4] {
        let place = try #require(evidence.selection.place(at: offset))
        let frame = evidence.frame(at: place)
        let source = try timelineSource(offset < 10 ? notes : slides)
        #expect(evidence.line(at: place) == source)
        #expect(frame.map { TimelineSource.screen($0.momentID) } == source)
        #expect(frame?.record.displayID == (offset < 10 ? firstDisplay : secondDisplay))
    }
}

@Test(arguments: [19.0, 21.0, 30.5])
func selectedTimelineDoesNotBorrowTheNextMomentsFirstFrame(first: TimeInterval) async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let notes = try fixture.moment(10, updated: 20, app: "Notes")
    let slides = try fixture.moment(20, updated: 30, app: "Slides")
    try fixture.frameRows([first])

    let evidence = try await TimelineEvidence.load(
        items: [notes, slides],
        context: fixture.context
    )
    let before = try #require(evidence.selection.place(at: 9))
    let after = try #require(evidence.selection.place(at: 10))
    let end = try #require(evidence.selection.place(at: evidence.selection.length))
    #expect(evidence.frame(at: before) == nil)
    #expect(evidence.frame(at: after)?.record.capturedAt == fixture.start.addingTimeInterval(first))
    #expect(evidence.frame(at: end) == evidence.frame(at: after))
}

@Test func selectedTimelineWaitsForTheNextScreenWhileSpeechContinues() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let speech = try fixture.speech(5, length: 20)
    let notes = try fixture.moment(10, updated: 15, app: "Notes")
    let slides = try fixture.moment(20, updated: 30, app: "Slides")
    try fixture.frameRows([11, 12], display: 1)
    try fixture.frameRows([19, 24], display: 2)
    let evidence = try await TimelineEvidence.load(
        items: [speech, notes, slides],
        context: fixture.context
    )
    func frameTime(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(frameTime(0) == nil)
    #expect(frameTime(14) == 12)
    #expect(frameTime(15) == 19)
}

@Test func timelineSpeechSelectionShowsOnlyFramesSavedDuringItsSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let slides = try fixture.moment(10, app: "Slides")
    _ = try fixture.moment(20, app: "Mail")
    try fixture.frameRows([9, 12, 19, 21, 23.5, 26])
    let spoken = try fixture.speech(21, length: 4)

    func offsets(_ items: [SearchItem]) async throws -> [[TimeInterval]] {
        try await TimelineEvidence.load(items: items, context: context).frames.map { frames in
            frames.map { $0.record.capturedAt.timeIntervalSince(fixture.start) }
        }
    }
    #expect(try await offsets([spoken]) == [[21, 23.5]])
    #expect(try await offsets([spoken, slides]) == [[9], [21, 23.5]])

    let evidence = try await TimelineEvidence.load(items: [spoken], context: context)
    #expect(evidence.selection.length == 4)
    #expect(evidence.lines.map(\.source) == [try timelineSource(spoken)])
    func shown(_ offset: TimeInterval) -> TimeInterval? {
        evidence.selection.place(at: offset).flatMap { evidence.frame(at: $0) }.map {
            $0.record.capturedAt.timeIntervalSince(fixture.start)
        }
    }
    #expect(shown(0) == 21)
    #expect(shown(1.9) == 21)
    #expect(shown(2.1) == nil)
    #expect(shown(2.5) == 23.5)
    #expect(shown(4) == 23.5)
}

@Test func timelineClipsHoldOnlyTheSelectedSpeech() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 6)
    let opening = try fixture.speech(0, length: 2, segment: tape)
    _ = try fixture.speech(2, length: 2, segment: tape)
    let closing = try fixture.speech(4.25, length: 1.5, segment: tape)
    let evidence = try await TimelineEvidence.load(
        items: [closing, opening],
        context: fixture.context
    )
    let items = [
        try timelineSource(opening): opening, try timelineSource(closing): closing,
    ]

    let clips = try await TimelineClip.load(
        evidence.speech,
        items: items,
        context: fixture.context,
        offloaded: nil
    )

    #expect(clips.map(\.source) == [try timelineSource(opening), try timelineSource(closing)])
    let heard = try clips.map { TimelineFixture.samples(in: try #require($0.data)) }
    let second = TimelineFixture.rate
    #expect(
        heard[0]
            == [Int16](repeating: 1_000, count: second) + [Int16](repeating: 2_000, count: second)
    )
    #expect(
        heard[1]
            == [Int16](repeating: 5_000, count: second * 3 / 4)
            + [Int16](repeating: 6_000, count: second * 3 / 4)
    )
    #expect(!heard.joined().contains(3_000))
    #expect(!heard.joined().contains(4_000))
}

@Test func timelineClipsRefuseChangedSpeechAndReportMissingAudio() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(0, seconds: 4)
    let line = try fixture.speech(1, length: 2, segment: tape)
    let source = try timelineSource(line)
    let evidence = try await TimelineEvidence.load(items: [line], context: context)
    func clips() async throws -> [TimelineClip] {
        try await TimelineClip.load(
            evidence.speech,
            items: [source: line],
            context: context,
            offloaded: nil
        )
    }

    try context.mediaFiles.store().delete(tape.file)
    let missing = try await clips()
    #expect(missing.map(\.source) == [source])
    #expect(missing.first?.data == nil)

    guard case .audio(var record) = line.source else {
        Issue.record("Expected a transcript")
        return
    }
    record.speaker = "Speaker 2"
    try context.database.transcripts.updateSpeakers(of: [record])
    await #expect(throws: TimelineChanged.self) { _ = try await clips() }

    let withoutAudio = try fixture.speech(20)
    let silent = try await TimelineEvidence.load(items: [withoutAudio], context: context)
    #expect(silent.lines.count == 1)
    #expect(silent.speech.isEmpty)
}

@Test func timelineAcceptsItemsExactlyAsSearchReturnsThem() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    try fixture.panel.screen(0)
    try fixture.panel.screen(40, app: "Editor", text: "Planning the editor work")
    try fixture.panel.audio(20)
    var phrase = RecallKit.SearchRequest(query: "project planning")
    phrase.phrase = true

    for request in [RecallKit.SearchRequest(query: ""), .init(query: "planning"), phrase] {
        let found = try await fixture.panel.search.results(request).items
        try #require(found.count >= 2)
        let evidence = try await TimelineEvidence.load(items: found, context: fixture.context)
        #expect(evidence.unavailable.isEmpty)
        #expect(evidence.lines.count == found.count)
        #expect(Set(evidence.lines.map(\.start)) == Set(found.map(\.time)))
    }
}

@Test func timelineHighlightsTheMomentThatIsStillRunning() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let long = try fixture.speech(0, length: 10, text: "Long line")
    let short = try fixture.speech(2, length: 2, stream: .system, text: "Short line")
    let evidence = try await TimelineEvidence.load(items: [short, long], context: fixture.context)
    func current(_ offset: TimeInterval) -> TimelineSource? {
        evidence.selection.place(at: offset).flatMap { evidence.line(at: $0) }
    }
    #expect(current(1) == (try timelineSource(long)))
    #expect(current(3) == (try timelineSource(short)))
    #expect(current(6) == (try timelineSource(long)))
    #expect(current(10) == (try timelineSource(long)))
}
