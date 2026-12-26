import Foundation
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp
@testable import RecallAudio

@MainActor
private func coveringSettings(_ fixture: TimelineFixture) -> SettingsModel {
    SettingsModel(
        login: LoginItem(service: FakeLoginItemService()),
        dataDirectory: fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in Issue.record("Unexpected settings action") }
    )
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingSettingsWithdrawsTheSoundQuestionOfAMoment() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let item = try fixture.speech(0)
    let panel = SearchPanelModel()
    let player = MomentDetailModel(gate: PreviewAudioGate())
    defer { player.stop() }
    panel.detail = item
    panel.detailPlayer = player
    await player.load(item: item, context: fixture.context)
    player.audioRange = 0...2
    player.askForSound()
    let asked = try #require(player.pendingSound)

    panel.showSettings(coveringSettings(fixture), starting: false)

    #expect(player.sound == .muted && player.pendingSound == nil)
    panel.returnToSearch()
    player.answerSound(asked, .play)
    #expect(player.sound == .muted && !player.playing)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingSettingsTakesBackTheSoundConsentOfATimeline() async throws {
    let fixture = try TimelineFixture()
    defer { fixture.clean() }
    let tape = try fixture.recording(0, seconds: 4)
    let line = try fixture.speech(0, length: 4, segment: tape)
    let sounds = SilentSounds()
    let player = TickScript().player(sounds)
    let panel = SearchPanelModel()
    defer { panel.closeTimeline() }
    panel.showTimeline([line], player: player)
    let session = try #require(panel.timeline)
    await player.load(items: session.items, context: fixture.context)
    player.consentToSound()
    try #require(player.sound == .on)

    panel.showSettings(coveringSettings(fixture), starting: false)
    #expect(player.sound == .muted && player.soundPlan == nil)
    panel.returnToSearch()

    #expect(panel.visibleTimeline === session)
    #expect(player.sound == .muted && !player.playing && sounds.events.isEmpty)
}
