import AppKit
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import SwiftUI
import Testing

@testable import RecallApp
@testable import RecallAudio

private let red: UInt32 = 0xFFFF_0000
private let blue: UInt32 = 0xFF00_00FF

private func milliseconds(since start: ContinuousClock.Instant) -> Int {
    let passed = (ContinuousClock.now - start).components
    return Int(passed.seconds * 1_000 + passed.attoseconds / 1_000_000_000_000_000)
}

@MainActor
private func waitFor(_ done: () -> Bool) async throws {
    for _ in 0..<200 where !done() {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(done())
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineRetriesTheSameFrameAfterItFailedToDecode() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let shot = try fixture.moment(20, updated: 23)
    let movie = try await fixture.movie(20.5, first: red, second: blue)
    let store = try fixture.context.mediaFiles.store()
    let saved = try store.read(movie.file)

    for retry in ["seek", "button"] {
        try store.delete(movie.file)
        let model = TickScript().player(SilentSounds())
        defer { model.stop() }
        await model.load(items: [shot], context: fixture.context)
        await model.settled()
        #expect(model.frameStage == .failed)
        #expect(model.image == nil)
        let failed = model.frame
        #expect(failed?.record.capturedAt == fixture.start.addingTimeInterval(20.5))

        model.retryFrame()
        await model.settled()
        #expect(model.frameStage == .failed)

        try store.write(saved, at: movie.file)
        var clock = ContinuousClock.now
        if retry == "seek" {
            model.seek(to: 0.5)
            #expect(model.frameStage == .failed)
            model.seek(to: 2)
            await model.settled()
            #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)
            clock = ContinuousClock.now
            model.seek(to: 0.5)
        } else {
            model.retryFrame()
        }
        #expect(model.frame == failed)
        #expect(model.frameStage == .loading)
        await model.settled()
        let took = milliseconds(since: clock)
        print("TIMELINE-TIMING retry-\(retry) ms=\(took)")
        #expect(model.frameStage == .shown)
        #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
        #expect(took < 5_000)
        model.seek(to: 0.5)
        #expect(model.frameStage == .shown)
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineShowsAnInstantMomentItsOwnFrameInsideALongerSelection() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let long = try fixture.moment(0, updated: 10, app: "Notes")
    let instant = try fixture.moment(5, app: "Slides")
    _ = try fixture.moment(12, app: "Mail")
    try fixture.frameRows([1, 2, 6, 8, 12.5])
    try fixture.frameRows([5.5], display: 2)
    guard case .screen(let notes) = long.source, case .screen(let slides) = instant.source else {
        Issue.record("Expected screen moments")
        return
    }

    let evidence = try await TimelineEvidence.load(
        items: [instant, long],
        context: fixture.context
    )
    #expect(evidence.selection.stretches.count == 1)
    let all = evidence.frames.joined()
    #expect(Set(all.map(\.momentID)) == [notes.id, slides.id])
    #expect(all.allSatisfy { $0.record.displayID == 1 })
    #expect(!all.contains { $0.record.capturedAt == fixture.start.addingTimeInterval(12.5) })
    func shown(_ time: TimeInterval) -> (TimeInterval, UUID)? {
        let offset = evidence.selection.offset(
            of: fixture.start.addingTimeInterval(time),
            in: 0
        )
        return offset.flatMap { evidence.selection.place(at: $0) }
            .flatMap { evidence.frame(at: $0) }
            .map { ($0.record.capturedAt.timeIntervalSince(fixture.start), $0.momentID) }
    }
    #expect(shown(0.5)?.0 == 1)
    #expect(shown(3)?.0 == 2)
    #expect(shown(5)?.0 == 6 && shown(5)?.1 == slides.id)
    #expect(shown(7)?.0 == 6)
    #expect(shown(9)?.0 == 8)

    let model = TickScript().player(SilentSounds())
    defer { model.stop() }
    await model.load(items: [long, instant], context: fixture.context)
    model.seek(toLine: try timelineSource(instant))
    #expect(model.frame?.momentID == slides.id)
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(6))
}

@MainActor
private func watcher(
    _ fixture: TimelineFixture,
    at offset: TimeInterval,
    sounds: SilentSounds = SilentSounds(),
    tick: TickScript = TickScript(),
    settle: Duration = .milliseconds(300)
) -> TimelinePlayerModel {
    let model = TimelinePlayerModel(
        makeSound: sounds.make,
        gate: PreviewAudioGate(),
        tick: tick.tick,
        refreshDelay: .milliseconds(20),
        watchWindow: (.milliseconds(100), settle),
        now: { fixture.start.addingTimeInterval(offset) }
    )
    tick.model = model
    return model
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineNamesSavingMissingAndSpeechOnlyParts() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let older = try fixture.moment(-3_600, updated: -3_597, app: "Notes")
    let spoken = try fixture.speech(20, length: 2)
    let middle = try fixture.moment(30, updated: 31, app: "Mail")
    let recent = try fixture.moment(40, updated: 43, app: "Slides")
    let model = watcher(fixture, at: 50, settle: .seconds(30))
    defer { model.stop() }

    await model.load(items: [recent, middle, spoken, older], context: fixture.context)
    #expect(model.evidence?.saving == [3])
    #expect(model.frameStage == .missing && model.canCheckAgain)
    model.seek(toLine: try timelineSource(spoken))
    #expect(model.frameStage == .speechOnly && !model.canCheckAgain)
    model.seek(toLine: try timelineSource(middle))
    #expect(model.frameStage == .missing)
    model.seek(toLine: try timelineSource(recent))
    #expect(model.frameStage == .saving && !model.canCheckAgain)
    #expect(model.frame == nil && model.frameMessage == nil)
    model.seek(toLine: try timelineSource(middle))
    model.checkAgain()
    #expect(model.evidence?.saving == [2, 3])
    #expect(model.frameStage == .saving)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelinePicksUpALateFrameForTheRecentScreenWhileSoundPlays() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let older = try fixture.moment(-3_600, updated: -3_598, app: "Notes")
    try await fixture.movie(-3_599.5, first: blue, second: blue)
    _ = try fixture.moment(10, app: "Mail")
    let recent = try fixture.moment(20, updated: 23, app: "Slides")
    let tape = try fixture.recording(20, seconds: 4)
    let line = try fixture.speech(20.5, length: 2, segment: tape)
    let sounds = SilentSounds()
    let model = TimelinePlayerModel(
        makeSound: sounds.make,
        gate: PreviewAudioGate(),
        tick: {
            try await Task.sleep(for: .milliseconds(5))
            return 0
        },
        refreshDelay: .milliseconds(20),
        watchWindow: (.milliseconds(100), .seconds(30)),
        now: { fixture.start.addingTimeInterval(30) }
    )
    defer { model.stop() }

    await model.load(items: [line, recent, older], context: fixture.context)
    await model.settled()
    #expect(model.evidence?.saving == [1])
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)
    model.consentToSound()
    model.seek(toLine: try timelineSource(line))
    #expect(model.frameStage == .saving)
    model.play()
    try await waitFor { sounds.sounding == [0] }

    try fixture.frameRows([10.5])
    try await Task.sleep(for: .milliseconds(80))
    #expect(model.frame == nil && model.frameStage == .saving)

    let clock = ContinuousClock.now
    try await fixture.movie(20.5, first: red, second: red)
    try await waitFor { model.frameStage == .shown }
    let took = milliseconds(since: clock)
    print("TIMELINE-TIMING late-frame-while-playing ms=\(took)")
    #expect(took < 5_000)
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
    #expect(model.playing)
    #expect(sounds.events.count == 1 && sounds.sounding == [0])
    #expect(model.evidence?.lines.count == 3)
    #expect(model.evidence?.saving == [1])
    model.pause()
    #expect(sounds.sounding.isEmpty)
    #expect(model.frameStage == .shown)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineStopsLookingWhenNothingArrivesAndSkipsChangedOrClosedSelections() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let recent = try fixture.moment(20, updated: 23)
    let model = watcher(fixture, at: 30)
    defer { model.stop() }

    await model.load(items: [recent], context: fixture.context)
    #expect(model.frameStage == .saving)
    await model.watched()
    #expect(model.evidence?.saving.isEmpty == true)
    #expect(model.frameStage == .missing && model.canCheckAgain)
    #expect(model.frame == nil && !model.frameLoading && model.frameMessage == nil)

    guard case .screen(var moment) = recent.source else {
        Issue.record("Expected a screen moment")
        return
    }
    moment.text += "\nOne more line"
    try database.moments.update(moment)
    try await fixture.movie(20.5, first: red, second: blue)
    model.checkAgain()
    #expect(model.frameStage == .saving)
    #expect(await model.refreshFrames() == false)
    await model.watched()
    #expect(model.evidence?.frames == [[]])
    #expect(model.frameStage == .missing && model.image == nil)

    model.stop()
    #expect(await model.refreshFrames() == false)
    #expect(model.evidence == nil && model.image == nil)

    let steady = try fixture.moment(60, updated: 62, app: "Notes")
    try await fixture.movie(58.5, first: blue, second: blue)
    let shown = try fixture.moment(62, updated: 65, app: "Slides")
    try await fixture.movie(62.5, first: red, second: red)
    let edited = watcher(fixture, at: 70, settle: .seconds(30))
    defer { edited.stop() }
    await edited.load(items: [shown, steady], context: fixture.context)
    await edited.settled()
    #expect(edited.evidence?.selection.stretches.count == 1)
    #expect(edited.frameStage == .shown && edited.evidence?.saving == [0])
    #expect(try TimelineFixture.color(of: edited.image).blueComponent > 0.8)
    guard case .screen(var grown) = shown.source, case .screen(let kept) = steady.source else {
        Issue.record("Expected screen moments")
        return
    }
    grown.text += "\nAnother line"
    try database.moments.update(grown)
    #expect(await edited.refreshFrames() == false)
    #expect(edited.evidence?.saving.isEmpty == true)
    #expect(edited.evidence?.frames.joined().allSatisfy { $0.momentID == kept.id } == true)
    #expect(edited.frameStage == .shown)
    #expect(try TimelineFixture.color(of: edited.image).blueComponent > 0.8)
    edited.seek(to: 4)
    await edited.settled()
    #expect(edited.frame == nil && edited.image == nil)

    let old = watcher(fixture, at: 3_600)
    defer { old.stop() }
    let quiet = try fixture.moment(100, updated: 103)
    await old.load(items: [quiet], context: fixture.context)
    #expect(old.evidence?.saving.isEmpty == true)
    #expect(old.frameStage == .missing)
    await old.watched()
}

@MainActor
private func redPixels(in host: NSView) throws -> Int {
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    var count = 0
    for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.redComponent > 0.8, color.greenComponent < 0.2, color.blueComponent < 0.2 {
                count += 1
            }
        }
    }
    return count
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineStageDrawsAFrameThatWasSavedAfterOpening() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let recent = try fixture.moment(20, updated: 23)
    let player = watcher(fixture, at: 30, settle: .seconds(30))
    defer { player.stop() }
    let size = NSSize(width: 720, height: 490)
    let host = NSHostingView(
        rootView: MomentTimeline(
            items: [recent],
            context: fixture.context,
            canAccess: { true },
            onBack: {},
            player: player
        )
        .frame(width: size.width, height: size.height)
        .background(Color.white)
    )
    host.frame = NSRect(origin: .zero, size: size)
    _ = try redPixels(in: host)
    await player.load(items: [recent], context: fixture.context)
    #expect(player.frameStage == .saving)
    #expect(try redPixels(in: host) == 0)

    let clock = ContinuousClock.now
    try await fixture.movie(20.5, first: red, second: blue)
    try await waitFor { player.frameStage == .shown }
    print("TIMELINE-TIMING drawn-late-frame ms=\(milliseconds(since: clock))")
    #expect(try redPixels(in: host) > 500)
    #expect(player.frameAccessibilityLabel?.hasPrefix("Screen frame saved at ") == true)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineNeverLendsAnOlderMomentsFrameToANewerOneWithoutFrames() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let notes = try fixture.moment(0, updated: 10, app: "Notes")
    try fixture.frameRows([1, 5, 9])
    let spoken = try fixture.speech(0, length: 60)
    _ = try fixture.moment(30, app: "Mail")
    try fixture.frameRows([30.5])
    let slides = try fixture.moment(40, updated: 50, app: "Slides")
    let model = watcher(fixture, at: 55, settle: .seconds(30))
    defer { model.stop() }

    await model.load(items: [slides, spoken, notes], context: fixture.context)
    #expect(model.evidence?.selection.stretches.count == 1)
    #expect(model.evidence?.saving == [0])
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(1))
    model.seek(to: 20)
    #expect(model.frame?.record.capturedAt == fixture.start.addingTimeInterval(9))
    model.seek(to: 45)
    #expect(model.frame == nil && model.image == nil)
    #expect(model.frameStage == .saving)
    let unselected = fixture.start.addingTimeInterval(30.5)
    let all = model.evidence?.frames.joined().map(\.record.capturedAt) ?? []
    #expect(!all.isEmpty && !all.contains(unselected))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func timelineRefreshDropsAChangedOlderMomentAndKeepsTheNewOnesLateFrames() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let older = try fixture.moment(20, updated: 22, app: "Notes")
    try await fixture.movie(18.5, first: blue, second: blue)
    let recent = try fixture.moment(22, updated: 25, app: "Slides")
    let model = watcher(fixture, at: 30, settle: .seconds(30))
    defer { model.stop() }

    await model.load(items: [recent, older], context: fixture.context)
    await model.settled()
    #expect(model.evidence?.selection.stretches.count == 1)
    #expect(model.evidence?.saving == [0])
    guard case .screen(var edited) = older.source, case .screen(let slides) = recent.source else {
        Issue.record("Expected screen moments")
        return
    }
    #expect(try TimelineFixture.color(of: model.image).blueComponent > 0.8)
    edited.text += "\nAnother line"
    try fixture.context.database.moments.update(edited)
    try await fixture.movie(22.5, first: red, second: red)
    func owners() -> [UUID] { model.evidence?.frames.joined().map(\.momentID) ?? [] }
    try await waitFor { owners().contains(slides.id) }
    #expect(owners().allSatisfy { $0 == slides.id })
    #expect(model.evidence?.saving == [0])
    #expect(model.frame == nil && model.image == nil)
    model.seek(toLine: try timelineSource(recent))
    #expect(model.frame?.momentID == slides.id)
    await model.settled()
    #expect(try TimelineFixture.color(of: model.image).redComponent > 0.8)
}
