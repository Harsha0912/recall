import Foundation
import RecallCore
import RecallKit
import RecallScreen
import Testing

@testable import RecallApp

private func recording(_ lines: String...) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.sourceLines = lines
    return state
}

@MainActor
struct TruthfulScreenMessagesTests {
    @Test(arguments: [
        "Visual record: stopped (needs Screen Recording permission), trying again in 2 s",
        "Visual record: stopped (low disk space, video resumes at 6 GB free), disk space gap from 9:00 AM",
        "Visual record: failed to start: private detail, trying again in 2 s",
        "Visual record: not answering after 10 s",
        "Visual record: stop still running after 10 s",
    ])
    func replaySaysWhenPicturesFail(line: String) {
        let state = recording("Screen text: recording, 2 moments", line)
        #expect(RecentCapture.shown(state, visualAllowed: true) == .screenFailed)
        #expect(RecentCapture(state, visualAllowed: true) == .recording)
    }

    @Test func replayDoesNotBlameTheScreenForOtherTrouble() {
        for line in [
            "Audio: mic not answering, system off",
            "Visual record: stopped",
            "Visual record: starting",
            "Visual record: recording, 9 frames kept, 1 segments saved, last failure: could not save video: \(EncoderTrouble.recovered)",
            "Visual record: recording, 9 frames kept, 1 segments saved, last failure: could not record coverage for saved video",
        ] {
            #expect(RecentCapture.shown(recording(line), visualAllowed: true) == .recording)
        }
        var off = recording("Visual record: failed to start: private detail")
        off.control.visualRecordEnabled = false
        #expect(RecentCapture.shown(off, visualAllowed: true) == .screenOff)
        var paused = recording("Visual record: failed to start: private detail")
        paused.control.paused = true
        #expect(RecentCapture.shown(paused, visualAllowed: true) == .paused)
        #expect(RecentCapture.shown(nil, visualAllowed: true) == nil)
    }

    @Test func replaySaysWhenTheScreensTextFails() {
        var state = recording()
        state.lastTick = .needsPermission
        #expect(RecentCapture.shown(state, visualAllowed: true) == .screenFailed)
        state.lastTick = .failed("Synthetic failure")
        #expect(RecentCapture.shown(state, visualAllowed: true) == .screenFailed)
        state.lastTick = nil
        #expect(RecentCapture.shown(state, visualAllowed: true) == nil)
        for line in [
            "Screen text: not answering after 10 s", "Screen text: stop still running after 10 s",
            "Screen text: failed to start: private detail",
        ] {
            #expect(RecentCapture.shown(recording(line), visualAllowed: true) == .screenFailed)
        }
        var quitting = recording()
        quitting.quitCleanupPending = true
        #expect(RecentCapture.shown(quitting, visualAllowed: true) == .screenFailed)
        #expect(RecentCapture(quitting, visualAllowed: true) == nil)
    }

    @Test func replaySaysWhatTheMenuSaysAboutAQuietOrStuckScreen() {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        var state = recording("Screen text: recording, 2 moments")
        state.quietStop = QuietStop(part: .looking, since: since)
        for tick in [MenuState.TickResult.recording, nil] {
            state.lastTick = tick
            #expect(RecentCapture.shown(state, visualAllowed: true) == .screenFailed)
            #expect(state.screenTextFails)
        }
        state.lastTick = .recording
        state.quietStop?.part = .pictures
        #expect(RecentCapture.shown(state, visualAllowed: true) == .screenFailed)
        #expect(!state.screenTextFails)
        #expect(RecentCapture.shown(state, visualAllowed: false) == .screenOff)
        state.quietStop?.part = .answering
        #expect(RecentCapture.shown(state, visualAllowed: true) == .recording)
        state.quietStop?.part = .looking
        state.control.paused = true
        #expect(RecentCapture.shown(state, visualAllowed: true) == .paused)

        var held = recording("Screen text: paused", "Visual record: not answering after 10 s")
        held.control.visualRecordEnabled = false
        #expect(!held.screenTextFails)
        held.screenIsHeld = true
        #expect(held.screenTextFails)
        #expect(RecentCapture.shown(held, visualAllowed: true) == .screenFailed)
    }

    @Test func anEmptyListDoesNotPromiseScreensThatCannotBeSaved() {
        let model = SearchPanelModel()
        var state = recording()
        model.update(state, search: nil)
        #expect(model.emptyAdvice == "Your recent screen and audio moments will appear here.")
        state.lastTick = .needsPermission
        model.update(state, search: nil)
        #expect(model.emptyAdvice.hasPrefix("New screens may not be saved right now."))
        state.control.paused = true
        model.update(state, search: nil)
        #expect(model.emptyAdvice == "Resume recording to capture new moments.")
        state.control.paused = false
        state.lastTick = .recording
        model.update(state, search: nil)
        #expect(model.emptyAdvice == "Your recent screen and audio moments will appear here.")
    }
}
