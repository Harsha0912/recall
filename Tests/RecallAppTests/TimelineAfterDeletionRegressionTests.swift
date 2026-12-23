import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallAudio
@testable import RecallStorage

@Test func aTimelineNoticesWhenOnlyTheSoundIsGone() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    let tape = try fixture.recording(0, seconds: 10)
    let line = try fixture.speech(1, length: 8, segment: tape)
    let source = try timelineSource(line)
    let evidence = try await TimelineEvidence.load(items: [line], context: fixture.context)
    try #require(evidence.speech[source] != nil)
    let before = try await evidence.gone(showing: nil, sounding: [source], database: database)
    #expect(before.isEmpty)

    let id = try #require(tape.id)
    try #require(try database.audioSegments.delete(id: id) != nil)

    let after = try await evidence.gone(showing: nil, sounding: [source], database: database)
    #expect(after.sound)
    #expect(after.sources.isEmpty)
    #expect(try database.transcripts.count() == 1)
}

@MainActor
@Test func aTimelineThatCannotBeRebuiltAfterADeletionCloses() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let database = fixture.context.database
    _ = try fixture.moment(15)
    try fixture.frameRows([20.5])
    let kept = try fixture.speech(20, length: 4, text: "Kept words")
    let deleted = try fixture.speech(100, length: 4, text: "Deleted words")
    let now = fixture.start.addingTimeInterval(7_200)
    let player = TimelinePlayerModel(
        makeSound: SilentSounds().make,
        gate: PreviewAudioGate(),
        cleanupDelay: .seconds(3_600),
        now: { now }
    )
    defer { player.stop() }
    await player.load(items: [kept, deleted], context: fixture.context)
    try #require(player.evidence?.lines.count == 2)
    try #require(player.evidence?.frames.joined().isEmpty == false)
    let removed = try database.transcripts.delete(
        from: fixture.start.addingTimeInterval(99),
        to: fixture.start.addingTimeInterval(105)
    )
    try #require(removed == 1)
    try database.database.locked {
        _ = try database.database.prepare("DROP TABLE away").step()
    }

    await player.removeGone()

    #expect(player.evidence == nil)
    #expect(!player.canShow)
    #expect(player.notice == "Recall couldn’t load this timeline. Open it again.")
}
