import AppKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor @Test(.timeLimit(.minutes(10)))
func aShownLocalScreenLeavesBeforeTheNewDisplaySetIsLookedUp() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let saved = fixture.start.addingTimeInterval(10)
    try await LocalPlayRig.save(into: fixture.context, at: saved)
    let model = TimelinePlayerModel(
        makeSound: SilentSounds().make,
        gate: PreviewAudioGate(),
        now: { fixture.start.addingTimeInterval(30) }
    )
    defer { model.stop() }
    model.configureRecent(seconds: 30)
    await model.load(items: [], context: fixture.context)
    model.seek(to: 10.2)
    await model.settled()
    try #require(model.localDisplays == [1])
    try #require(model.localPicture?.capturedAt == saved && model.image != nil)

    var cleared: [Bool] = []
    model.beforeLocalLookup = { [weak model] in
        guard let model, model.localDisplays == [1, 2] else { return }
        cleared.append(model.image == nil && model.localPicture == nil)
    }
    try await LocalPlayRig.save(into: fixture.context, at: saved, display: 2)
    await model.refreshRecent()
    await model.settled()

    #expect(cleared.first == true)
    #expect(model.localDisplays == [1, 2])
    #expect(model.image == nil && model.localPicture == nil)
    #expect(model.localStatus == .ambiguous)
}
