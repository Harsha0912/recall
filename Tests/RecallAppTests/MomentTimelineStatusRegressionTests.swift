import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallApp

@MainActor @Test func aTimelineOpenedFromOneMomentKnowsWhatIsBeingRecorded() {
    let model = SearchPanelModel()
    let player = TickScript().player(SilentSounds())
    defer { player.stop() }
    let item = SearchItem(
        source: .screen(
            Moment(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Plan",
                text: "Made-up page",
                source: .accessibility
            )
        ),
        snippet: "",
        score: 1,
        foundBy: [.keyword]
    )
    let recording = audioState("Audio: mic recording, system off, 0 clips saved")
    model.update(recording, search: nil)

    model.showMoment(item, player: player)
    #expect(model.timeline?.player.audio() == AudioCapture(recording: [.mic], unknown: []))

    model.update(MenuState(), search: nil)
    #expect(model.timeline?.player.audio() == .unknown)
}
