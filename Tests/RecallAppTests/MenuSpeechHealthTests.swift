import Foundation
import RecallCore
import Testing

@testable import RecallApp

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let healthySpeech = "Transcription: 4 chunks transcribed"
private let failingSpeech =
    "Transcription: 0 chunks transcribed, 3 failed, last: synthetic, 3 clips pending"
private let failedCallSpeech =
    "Transcription: 5 chunks transcribed, 1 failed in system audio, last: synthetic"
private let reviewDiagnostics = MenuButton(
    title: "Review Status…",
    action: .settings(.diagnostics)
)

private func speaking(_ transcription: String) -> MenuState {
    var state = MenuState()
    state.isDatabaseOpen = true
    state.lastTick = .recording
    state.sourceLines = [
        "Screen text: recording, 3 moments",
        "Audio: mic recording, 3 clips saved",
        transcription,
    ]
    state.lastScreenText = now.addingTimeInterval(-3)
    state.lastMicEnd = now.addingTimeInterval(-4)
    return state
}

private func infoLines(_ state: MenuState) -> [String] {
    MenuModel.entries(for: state, now: now).compactMap {
        if case .info(let text) = $0 { return text }
        return nil
    }
}

@Test func healthySpeechKeepsRecordingAndSavedAges() {
    let state = speaking(healthySpeech)
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago"])
    #expect(state.menuWarning == nil)
}

@Test func failingTranscriptionDropsTheSavedClaimAndOffersDiagnostics() {
    let state = speaking(failingSpeech)
    let entries = MenuModel.entries(for: state, now: now)
    #expect(infoLines(state) == ["Recording Limited"])
    #expect(state.savedAges(at: now) == nil)
    #expect(!infoLines(state).contains { $0.contains("Mic") || $0.contains("ago") })
    #expect(state.menuWarning == reviewDiagnostics)
    #expect(entries.contains(.button(reviewDiagnostics)))
    #expect(!String(describing: entries).contains("synthetic"))
    #expect(SettingsSection.diagnostics.entries(for: state).contains(.info(failingSpeech)))
}

@Test(arguments: [
    "Transcription: 1 chunks transcribed, 2 clips pending",
    "Transcription: 0 chunks transcribed, 4 waiting, 4 clips pending",
    "Transcription: 2 chunks transcribed, 1 empty with sound",
    "Transcription: 2 chunks transcribed, 1 to try again at the next launch",
    "Transcription: retrying",
    "Meaning index: 0 indexed, 1 failed, last: synthetic",
    failedCallSpeech,
])
func onlyACurrentTranscriptionFailureLimitsTheMenu(_ line: String) {
    let control = speaking(line)
    #expect(infoLines(control) == ["Recording", "Screen 3s · Mic 4s ago"])
    #expect(control.menuWarning == nil)
    var failing = control
    failing.sourceLines[2] = failingSpeech
    #expect(infoLines(failing) == ["Recording Limited"])
    #expect(failing.menuWarning == reviewDiagnostics)
}

@Test func theMenuRecoversWhenTranscriptionSucceedsAgain() {
    var state = speaking(failingSpeech)
    #expect(infoLines(state) == ["Recording Limited"])
    state.sourceLines[2] = "Transcription: 1 chunks transcribed, 2 clips pending"
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago"])
    #expect(state.menuWarning == nil)
}

@Test func aSystemAudioFailureLimitsTheMenuOnlyDuringACall() {
    var state = speaking(failedCallSpeech)
    state.sourceLines[1] = "Audio: mic recording, 3 clips saved, system recording, 2 clips saved"
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago"])
    #expect(state.menuWarning == nil)
    state.control.callMode = true
    #expect(infoLines(state) == ["Recording Limited"])
    #expect(state.menuWarning == reviewDiagnostics)
    #expect(SettingsSection.diagnostics.entries(for: state).contains(.info(failedCallSpeech)))
    state.sourceLines[2] = healthySpeech
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago"])
    #expect(state.menuWarning == nil)
    state.control.callMode = false
    state.sourceLines[2] =
        "Transcription: 0 chunks transcribed, 1 failed, last: synthetic, "
        + "1 failed in system audio, last: synthetic"
    #expect(infoLines(state) == ["Recording Limited"])
    #expect(state.menuWarning == reviewDiagnostics)
}

@Test func pausedLockedAndAsleepStatesWinWithoutSavedClaims() {
    var state = speaking(failingSpeech)
    state.control.paused = true
    #expect(infoLines(state) == ["Paused"])
    #expect(state.menuWarning == nil)
    state.control.paused = false
    state.isAway = true
    #expect(infoLines(state) == ["Paused While Locked"])
    #expect(state.menuWarning == nil)
    state.isAway = false
    state.isAsleep = true
    #expect(infoLines(state) == ["Paused While Asleep"])
    #expect(state.menuWarning == nil)
    #expect(state.savedAges(at: now) == nil)
}

@Test func permissionLossOutranksTranscriptionFailure() {
    var state = speaking(failingSpeech)
    state.sourceLines[1] = "Audio: mic needs Microphone permission"
    #expect(infoLines(state) == ["Microphone Access Needed"])
    #expect(state.menuWarning?.action == .settings(.permissions))
    #expect(state.savedAges(at: now) == nil)
}

@Test func blockedSourcesNeverShowSavedAges() {
    let blocked = [
        "Audio: mic recording, last save failed: synthetic, 0 clips saved",
        "Audio: mic saving nothing (synthetic)",
        "Audio: mic waiting to retry (synthetic)",
        "Audio: failed to start: synthetic",
        "Screen text: error: synthetic",
    ]
    for line in blocked {
        var state = speaking(healthySpeech)
        state.sourceLines[1] = line
        #expect(infoLines(state) == ["Recording Limited"])
        #expect(state.menuWarning == reviewDiagnostics)
        #expect(state.savedAges(at: now) == nil)
    }
}

@Test func nothingSavedYetMakesNoSavedClaim() {
    var state = speaking(healthySpeech)
    state.lastScreenText = nil
    state.lastMicEnd = nil
    #expect(infoLines(state) == ["Recording"])
    state.lastMicEnd = now.addingTimeInterval(5)
    #expect(infoLines(state) == ["Recording"])
    state.lastTick = nil
    state.lastMicEnd = now.addingTimeInterval(-4)
    #expect(infoLines(state) == ["Starting…"])
}

@Test func activeTranscriptionDistinguishesAudioFromSearchableSpeech() {
    let line = "Transcription: 0 chunks transcribed, processing mic audio"
    var state = speaking(line)
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago", "Processing mic audio…"])
    #expect(state.menuWarning == nil)
    state.control.paused = true
    #expect(!infoLines(state).contains("Processing mic audio…"))
    state.control.paused = false
    state.sourceLines[2] = line + ", 1 failed, last: synthetic"
    #expect(infoLines(state) == ["Recording Limited"])
    state.sourceLines[2] = healthySpeech
    #expect(infoLines(state) == ["Recording", "Screen 3s · Mic 4s ago"])
}

@Test func micDeliveryStallLowersRecordingStatusUntilInputReturns() {
    var state = speaking(healthySpeech)
    state.sourceLines[1] =
        "Audio: mic saving nothing (no microphone input for 10 seconds. Check Sound → Input), system off, 0 clips saved"
    #expect(infoLines(state) == ["Recording Limited"])
    #expect(state.menuWarning == reviewDiagnostics)
    #expect(state.savedAges(at: now) == nil)
    #expect(AudioCapture(state).unknown.contains(.mic))
    #expect(!AudioCapture(state).recording.contains(.mic))
    state.sourceLines[1] = "Audio: mic recording, system off, 1 clip saved"
    #expect(state.menuWarning == nil)
    #expect(AudioCapture(state).recording.contains(.mic))
}

@Test func aMacWithoutAMicrophoneIsRecordingAndSaysSo() {
    var state = speaking(healthySpeech)
    state.sourceLines[1] = "Audio: mic not connected, system off, 0 clips saved"
    #expect(state.menuStatus == "Recording • No Microphone")
    #expect(state.menuWarning == nil)
    #expect(
        SettingsSection.sound.entries(for: state).contains(.info(SettingsSection.noMicrophoneNote))
    )
    #expect(!AudioCapture(state).recording.contains(.mic))
    #expect(!AudioCapture(state).unknown.contains(.mic))
    state.sourceLines[1] = "Audio: mic recording, system off, 0 clips saved"
    #expect(state.menuStatus == "Recording")
    #expect(
        !SettingsSection.sound.entries(for: state).contains(.info(SettingsSection.noMicrophoneNote))
    )
}
