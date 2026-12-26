import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

private let spokenOrigin = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
private final class ChangingCapture {
    let before = AudioCapture(recording: [.mic], unknown: [])
    let after = AudioCapture(recording: [.mic, .system], unknown: [])
    var readsBeforeChange = Int.max

    func read() -> AudioCapture {
        guard readsBeforeChange > 0 else { return after }
        readsBeforeChange -= 1
        return before
    }
}

@Test func speechDeletedWhileItsAudioComesBackIsReadAgain() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(0, seconds: 4)
    let line = try fixture.speech(1, length: 2, segment: tape)
    let source = try timelineSource(line)
    let evidence = try await TimelineEvidence.load(items: [line], context: context)
    try #require(evidence.speech[source] != nil)
    let bytes = try context.mediaFiles.store().read(tape.file)
    try context.mediaFiles.store().delete(tape.file)
    let start = fixture.start
    let offloaded = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { file in
        try context.mediaFiles.store().write(bytes, at: file)
        _ = try context.database.transcripts.delete(from: start, to: start.addingTimeInterval(4))
    }

    await #expect(throws: TimelineChanged.self) {
        _ = try await TimelineClip.load(
            evidence.speech,
            items: [source: line],
            context: context,
            offloaded: offloaded
        )
    }
    #expect(try context.database.transcripts.count() == 0)
}

@Test(arguments: [URLError.Code.notConnectedToInternet, .badServerResponse])
func aSoundThatNeedsTheInternetIsToldApart(code: URLError.Code) async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(0, seconds: 4)
    let line = try fixture.speech(1, length: 2, segment: tape)
    let source = try timelineSource(line)
    let evidence = try await TimelineEvidence.load(items: [line], context: context)
    try context.mediaFiles.store().delete(tape.file)
    let offloaded = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { _ in throw URLError(code) }

    let clips = try await TimelineClip.load(
        evidence.speech,
        items: [source: line],
        context: context,
        offloaded: offloaded
    )

    #expect(clips.map(\.source) == [source])
    #expect(clips.allSatisfy { $0.data == nil })
    #expect(clips.map(\.isUnreached) == [code == .notConnectedToInternet])
}

@MainActor @Test
func detailSaysThatItsSoundNeedsTheInternet() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let tape = try fixture.recording(0, seconds: 4)
    let item = try fixture.speech(0, length: 4, segment: tape)
    try context.mediaFiles.store().delete(tape.file)
    let offline = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { _ in throw URLError(.notConnectedToInternet) }
    let model = MomentDetailModel(gate: PreviewAudioGate())
    defer { model.stop() }

    await model.load(item: item, context: context, offloaded: offline)

    #expect(model.audioRange == nil)
    #expect(model.audioMessage == OpeningProblem.unreachedAudio(.openAgain))
}

@MainActor @Test
func detailAsksAgainWhenRecordingChangesRightAfterTheAnswer() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    var wave = TimelineFixture.markedWave(seconds: 4)
    wave.resetBytes(in: 44..<wave.count)
    let file = try fixture.context.mediaFiles.store().write(
        wave,
        kind: .audio,
        startedAt: fixture.start,
        fileExtension: "wav"
    )
    let tape = try fixture.context.database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: file,
            startedAt: fixture.start,
            endedAt: fixture.start.addingTimeInterval(4),
            bytes: wave.count
        )
    )
    let item = try fixture.speech(0, length: 4, segment: tape)
    let capture = ChangingCapture()
    let model = MomentDetailModel(gate: PreviewAudioGate())
    defer { model.stop() }
    await model.load(item: item, context: fixture.context, audio: { capture.read() })
    try #require(model.audioRange != nil)
    model.togglePlayback()
    let shown = try #require(model.pendingSound)
    #expect(model.soundPlan?.capture == capture.before)

    capture.readsBeforeChange = 1
    model.answerSound(shown, .play)

    #expect(!model.playing)
    #expect(model.sound == .asking)
    #expect(model.soundPlan?.capture == capture.after)
    #expect(model.pendingSound.map { $0.id != shown.id } == true)
}

@Test func anOldScreenUnderLongSpeechIsNotStillBeingSaved() throws {
    let speech = SearchItem(
        source: .audio(
            TranscriptRecord(
                id: 1,
                stream: .mic,
                startedAt: spokenOrigin,
                endedAt: spokenOrigin.addingTimeInterval(1_000),
                text: "Long talk"
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
    let screen = SearchItem(
        source: .screen(
            Moment(
                timestamp: spokenOrigin.addingTimeInterval(10),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Plan",
                text: "Synthetic plan",
                source: .accessibility,
                updatedAt: spokenOrigin.addingTimeInterval(20)
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
    let selection = TimelineSelection(
        periods: TimelineSelection.periods(from: [speech, screen]).kept
    )
    try #require(selection.stretches.count == 1)

    let soon = spokenOrigin.addingTimeInterval(300)
    let later = spokenOrigin.addingTimeInterval(1_010)
    #expect(TimelineEvidence.recent(selection, now: soon) == [0])
    #expect(TimelineEvidence.recent(selection, now: later).isEmpty)
}
