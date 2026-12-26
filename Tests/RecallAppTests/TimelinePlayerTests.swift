import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private let red: UInt32 = 0xFFFF_0000
private let blue: UInt32 = 0xFF00_00FF

@MainActor @Test(.timeLimit(.minutes(1)))
func timelinePlaysASingleSpokenMomentAndStopsAtItsEnd() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 4)
    let only = try fixture.speech(1, length: 2, segment: tape)
    let sounds = SilentSounds()
    let script = TickScript()
    let model = script.player(sounds)
    defer { model.stop() }

    await model.load(items: [only], context: fixture.context)
    model.consentToSound()
    #expect(model.canShow)
    #expect(model.evidence?.lines.count == 1)
    #expect(model.evidence?.selection.length == 2)
    #expect(model.silent.isEmpty)
    model.play()
    #expect(model.playing)
    await model.finished()

    #expect(!model.playing)
    #expect(model.offset == 2)
    #expect(sounds.events == [.play(0, 0), .stop(0)])
    let second = TimelineFixture.rate
    #expect(
        sounds.clips == [
            [Int16](repeating: 2_000, count: second) + [Int16](repeating: 3_000, count: second)
        ]
    )
    #expect(script.times.allSatisfy { only.time <= $0 && $0 <= only.time.addingTimeInterval(2) })
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineShowsASingleScreenMomentWithItsOwnFrameAndNoSound() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    _ = try fixture.moment(0, app: "Mail")
    let shot = try fixture.moment(10, app: "Slides")
    try await fixture.movie(9.5, first: red, second: blue)
    let sounds = SilentSounds()
    let script = TickScript(step: 0.5)
    let model = script.player(sounds)
    defer { model.stop() }

    await model.load(items: [shot], context: fixture.context)
    await model.settled()
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(9.5))
    let color = try TimelineFixture.color(of: model.image)
    #expect(color.redComponent > 0.8 && color.blueComponent < 0.2)
    #expect(model.frameAccessibilityLabel?.hasPrefix("Screen frame saved at ") == true)
    model.play()
    await model.finished()

    #expect(model.offset == TimelineStretch.instantDwell)
    #expect(script.count == 4)
    #expect(script.times.allSatisfy { $0 == shot.time })
    #expect(sounds.events.isEmpty && sounds.clips.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineNeverPlaysAcrossAnUnselectedGap() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 6)
    let opening = try fixture.speech(0, length: 2, segment: tape)
    _ = try fixture.speech(2, length: 2, segment: tape, text: "Unselected words")
    let closing = try fixture.speech(4, length: 2, segment: tape)
    let sounds = SilentSounds()
    let script = TickScript()
    let model = script.player(sounds)
    defer { model.stop() }
    var overlapped = false
    script.onTick = { _ in overlapped = overlapped || sounds.sounding.count > 1 }

    await model.load(items: [closing, opening], context: fixture.context)
    model.consentToSound()
    #expect(model.evidence?.lines.map(\.text) == ["Synthetic speech", "Synthetic speech"])
    #expect(model.evidence?.selection.skipped(before: 1) == 2)
    model.play()
    await model.finished()

    #expect(model.offset == 4)
    #expect(sounds.events == [.play(0, 0), .stop(0), .play(1, 0), .stop(1)])
    #expect(!overlapped)
    let heard = Set(sounds.clips.joined())
    #expect(heard == [1_000, 2_000, 5_000, 6_000])
    let seconds = script.times.map { $0.timeIntervalSince(fixture.start) }
    #expect(seconds.allSatisfy { (0...2).contains($0) || (4...6).contains($0) })
    #expect(seconds.contains { $0 < 2 } && seconds.contains { $0 >= 4 })
    #expect(seconds == seconds.sorted())
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelinePlaysOverlappingMicrophoneAndSystemSpeechTogether() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let mic = try fixture.recording(0, seconds: 4)
    let system = try fixture.recording(0, seconds: 4, stream: .system)
    let said = try fixture.speech(0, length: 2, segment: mic)
    let heard = try fixture.speech(1, length: 2, stream: .system, segment: system)
    let sounds = SilentSounds()
    let script = TickScript()
    let model = script.player(sounds)
    defer { model.stop() }

    await model.load(items: [heard, said], context: fixture.context)
    model.consentToSound()
    #expect(model.evidence?.selection.stretches.count == 1)
    #expect(model.evidence?.lines.map(\.source.track) == [.microphone, .system])
    model.seek(to: 0.5)
    model.play()
    await model.finished()

    #expect(sounds.events == [.play(0, 0.5), .play(1, 0), .stop(0), .stop(1)])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineRejectsARecordChangedAfterItWasOpened() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 6)
    let opening = try fixture.speech(0, length: 2, segment: tape, text: "Opening words")
    let closing = try fixture.speech(4, length: 2, segment: tape, text: "Closing words")
    let sounds = SilentSounds()
    let model = TickScript().player(sounds)
    defer { model.stop() }
    await model.load(items: [opening, closing], context: fixture.context)
    model.consentToSound()
    #expect(model.evidence?.lines.count == 2)

    guard case .audio(var record) = closing.source else {
        Issue.record("Expected a transcript")
        return
    }
    record.speaker = "Speaker 2"
    try fixture.context.database.transcripts.updateSpeakers(of: [record])
    model.seek(toLine: try timelineSource(closing))
    model.play()
    await model.finished()

    #expect(!model.playing)
    #expect(sounds.clips.isEmpty && sounds.events.isEmpty)
    #expect(model.evidence?.lines.map(\.text) == ["Opening words"])
    #expect(model.evidence?.unavailable.map(\.reason) == [.changed])
    #expect(model.offset == 0)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineChecksTheRecordAgainBeforeEveryReplay() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 2)
    let line = try fixture.speech(0, segment: tape, text: "Replayed words")
    let sounds = SilentSounds()
    let model = TickScript(step: 0.5).player(sounds)
    defer { model.stop() }
    await model.load(items: [line], context: fixture.context)
    model.consentToSound()
    model.play()
    await model.finished()
    #expect(sounds.events == [.play(0, 0), .stop(0)])
    #expect(!model.audible)

    model.play()
    await model.finished()
    #expect(sounds.events == [.play(0, 0), .stop(0), .play(1, 0), .stop(1)])

    try fixture.context.database.transcripts.delete(
        from: fixture.start,
        to: fixture.start.addingTimeInterval(2)
    )
    model.play()
    await model.finished()
    #expect(sounds.clips.count == 2)
    #expect(sounds.events.count == 4)
    #expect(model.evidence?.lines.isEmpty == true)
    #expect(model.evidence?.unavailable.map(\.reason) == [.deleted])
    #expect(!model.playing)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineStopsOnTeardownAndWhenAccessIsWithdrawn() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 6)
    let line = try fixture.speech(0, length: 6, segment: tape)
    let shot = try fixture.moment(0, updated: 6)
    try await fixture.movie(0.5, first: red, second: blue)

    for teardown in [true, false] {
        let sounds = SilentSounds()
        let script = TickScript()
        let model = script.player(sounds)
        var open = true
        script.onTick = { count in
            guard count == 3 else { return }
            if teardown { model.stop() } else { open = false }
        }
        await model.load(items: [line, shot], context: fixture.context, canAccess: { open })
        await model.settled()
        model.consentToSound()
        #expect(model.image != nil)
        model.play()
        await model.finished()

        #expect(script.count == 3)
        #expect(sounds.events == [.play(0, 0), .stop(0)])
        #expect(!model.playing && !model.canShow)
        #expect(model.evidence == nil && model.image == nil && model.frame == nil)
        #expect(model.offset == 0)
        model.play()
        model.seek(to: 3)
        #expect(!model.playing && model.offset == 0)
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineSeekingClearsTheOldFrameBeforeShowingTheExactOne() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(20, updated: 23)
    try await fixture.movie(20.5, first: red, second: blue)
    let model = TickScript().player(SilentSounds())
    defer { model.stop() }
    func captured() -> TimeInterval? {
        model.frame.map { $0.record.capturedAt.timeIntervalSince(fixture.start) }
    }

    await model.load(items: [shot], context: fixture.context)
    #expect(model.frameLoading && model.image == nil)
    await model.settled()
    #expect(captured() == 20.5)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)

    model.seek(to: 2)
    #expect(captured() == 21.25)
    #expect(model.image == nil && model.frameLoading)
    #expect(model.frameAccessibilityLabel == nil)
    await model.settled()
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)

    model.seek(to: 2.5)
    #expect(model.image != nil)

    for _ in 0..<6 {
        model.seek(to: 0.25)
        #expect(model.image == nil)
        model.seek(to: 2)
        #expect(model.image == nil)
    }
    model.seek(to: 0.25)
    let superseded = Task { await model.settled() }
    model.seek(to: 2)
    await superseded.value
    await model.settled()
    #expect(captured() == 21.25)
    let final = try TimelineFixture.color(of: model.image)
    #expect(final.blueComponent > 0.8 && final.redComponent < 0.2)

    model.seek(to: 0.25)
    model.stop()
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.image == nil && model.frame == nil && !model.frameLoading)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineReportsMissingFramesAndAudioWithoutLosingTheTranscript() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let shot = try fixture.moment(20, updated: 23)
    try await fixture.movie(20.5, first: red, second: blue)
    let bare = try fixture.speech(40, text: "Words without sound")
    let tape = try fixture.recording(60, seconds: 2)
    let lost = try fixture.speech(60, segment: tape, text: "Words whose file is gone")
    let sounds = SilentSounds()
    let model = TickScript(step: 0.5).player(sounds)
    defer { model.stop() }

    await model.load(items: [shot, bare, lost], context: context)
    await model.settled()
    #expect(model.silent == [try timelineSource(bare)])
    #expect(model.image != nil)

    model.seek(toLine: try timelineSource(bare))
    #expect(model.frame == nil && model.image == nil && !model.frameLoading)
    #expect(model.frameMessage == nil)

    try context.mediaFiles.store().delete(tape.file)
    model.consentToSound()
    model.play()
    await model.finished()
    #expect(model.offset == model.evidence?.selection.length)
    #expect(sounds.events.isEmpty && sounds.clips.isEmpty)
    #expect(model.silent == [try timelineSource(bare), try timelineSource(lost)])
    #expect(model.evidence?.lines.map(\.text).contains("Words whose file is gone") == true)

    try context.database.moments.delete(
        from: fixture.start.addingTimeInterval(20),
        to: fixture.start.addingTimeInterval(24)
    )
    model.seek(to: 2)
    await model.settled()
    #expect(model.image == nil)
    #expect(model.frameMessage == "This frame is no longer available.")
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelinePictureThatNeedsTheInternetOffersToTryAgain() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let shot = try fixture.moment(20, updated: 23)
    try await fixture.movie(20.5, first: red, second: blue)
    let movie = try #require(
        try context.database.video.segments(from: .distantPast, to: .distantFuture).first
    )
    try context.mediaFiles.store().delete(movie.file)
    let offline = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { _ in throw URLError(.notConnectedToInternet) }
    let model = TickScript(step: 0.5).player(SilentSounds())
    defer { model.stop() }

    await model.load(items: [shot], context: context, offloaded: offline)
    await model.settled()

    #expect(model.image == nil)
    #expect(model.frameMessage == OpeningProblem.unreachedVideo(.tryAgain))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineTellsSoundThatNeedsTheInternetApart() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let context = fixture.context
    let away = try fixture.recording(0, seconds: 2)
    let far = try fixture.speech(0, segment: away)
    let broken = try fixture.recording(60, seconds: 2)
    let lost = try fixture.speech(60, segment: broken)
    try context.mediaFiles.store().delete(away.file)
    try context.mediaFiles.store().delete(broken.file)
    let offloaded = OffloadedMedia(
        mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
    ) { file in
        throw URLError(file == away.file ? .notConnectedToInternet : .badServerResponse)
    }
    let model = TickScript(step: 0.5).player(SilentSounds())
    defer { model.stop() }

    await model.load(items: [far, lost], context: context, offloaded: offloaded)
    model.consentToSound()
    model.play()
    await model.finished()

    #expect(model.silent == [try timelineSource(far), try timelineSource(lost)])
    #expect(model.unreached == [try timelineSource(far)])

    await model.load(items: [far, lost], context: context, offloaded: offloaded)
    #expect(model.unreached.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineKeepsGoingSilentlyWhenSoundCannotStart() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 2)
    let line = try fixture.speech(0, segment: tape)
    let sounds = SilentSounds()
    sounds.refusesToPlay = true
    let model = TickScript(step: 0.5).player(sounds)
    defer { model.stop() }

    await model.load(items: [line], context: fixture.context)
    model.consentToSound()
    model.play()
    await model.finished()

    #expect(model.offset == 2)
    #expect(sounds.events.isEmpty)
    #expect(model.silent == [try timelineSource(line)])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineKeysScrubJumpBetweenMomentsAndToggle() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let first = try fixture.speech(0)
    let second = try fixture.speech(10)
    let shot = try fixture.moment(20)
    let model = TickScript().player(SilentSounds())
    defer { model.stop() }
    await model.load(items: [shot, second, first], context: fixture.context)
    #expect(model.evidence?.selection.starts == [0, 2, 4])
    let spoken = try timelineSource(second)
    let screen = try timelineSource(shot)
    #expect(model.currentLine == (try timelineSource(first)))

    model.key(125)
    #expect(model.offset == 2 && model.currentLine == spoken)
    model.key(125)
    #expect(model.offset == 4 && model.currentLine == screen)
    model.key(125)
    #expect(model.offset == 4)
    model.key(126)
    #expect(model.offset == 2)
    model.key(124)
    #expect(model.offset == 3)
    #expect(model.place?.time == fixture.start.addingTimeInterval(11))
    model.seek(to: 3.75)
    model.key(126)
    #expect(model.offset == 2)
    model.key(126)
    #expect(model.offset == 0)
    model.key(123)
    #expect(model.offset == 0)
    model.key(119)
    #expect(model.offset == 6)
    model.key(115)
    #expect(model.offset == 0)
    model.key(3)
    #expect(model.expanded)
    model.key(3)
    #expect(!model.expanded)
    model.key(49)
    #expect(model.playing)
    model.key(40)
    #expect(!model.playing)
    model.key(7)
    #expect(model.offset == 0 && !model.playing)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineDownArrowNeverJumpsBackwardsThroughNestedMoments() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let long = try fixture.speech(0, length: 10)
    let nested = try fixture.speech(2, length: 2, stream: .system)
    let later = try fixture.speech(20, length: 2)
    let model = TickScript().player(SilentSounds())
    defer { model.stop() }
    await model.load(items: [later, nested, long], context: fixture.context)
    #expect(model.evidence?.selection.starts == [0, 10])

    model.seek(to: 6)
    model.key(125)
    #expect(model.offset == 10)
    model.key(125)
    #expect(model.offset == 10)
    model.key(126)
    #expect(model.offset == 2)
    model.seek(to: 6)
    model.key(126)
    #expect(model.offset == 2)
    model.key(126)
    #expect(model.offset == 0)
    model.key(126)
    #expect(model.offset == 0)
}
