import Foundation
import Testing

@testable import RecallCore

private func encoded(_ state: RecordingState) throws -> [String: Any] {
    let data = try JSONEncoder().encode(state)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decoded(_ text: String) throws -> RecordingState {
    try JSONDecoder().decode(RecordingState.self, from: Data(text.utf8))
}

@Test func theTrialIsOffAndUnwrittenByDefault() throws {
    let state = RecordingState()

    #expect(state.visualTrial == .off)
    #expect(RecordingState.unreadable.visualTrial == .off)
    #expect(try encoded(state)["visualTrial"] == nil)
    #expect(try decoded(#"{"paused": false}"#) == state)
}

@Test func eachTrialSwitchTurnsOnAlone() throws {
    var steady = RecordingState()
    steady.visualTrial.steadySampling = true
    var unread = RecordingState()
    unread.visualTrial.keepUnreadAddressLocally = true

    #expect(!steady.visualTrial.keepUnreadAddressLocally)
    #expect(!unread.visualTrial.steadySampling)
    #expect(steady != unread)
    #expect(try decoded(String(decoding: JSONEncoder().encode(steady), as: UTF8.self)) == steady)
    #expect(try decoded(String(decoding: JSONEncoder().encode(unread), as: UTF8.self)) == unread)
    let written = try #require(try encoded(steady)["visualTrial"] as? [String: Bool])
    #expect(written["steadySampling"] == true)
}

@Test func turningTheTrialOffRemovesItFromTheFile() throws {
    var state = RecordingState(callMode: true)
    state.visualTrial.steadySampling = true
    state.visualTrial.steadySampling = false

    #expect(state == RecordingState(callMode: true))
    #expect(try encoded(state)["visualTrial"] == nil)
}

@Test func aDamagedTrialReadsAsOffWithoutPausing() throws {
    for text in [
        #"{"visualTrial": true}"#,
        #"{"visualTrial": {"steadySampling": "yes"}}"#,
        #"{"visualTrial": {"steadySampling": false, "keepUnreadAddressLocally": 1}}"#,
        #"{"visualTrial": {}}"#,
        #"{"visualTrial": null}"#,
    ] {
        let state = try decoded(text)
        #expect(state.visualTrial == .off)
        #expect(!state.paused)
        #expect(state == RecordingState())
    }
}

@Test func aTrialSwitchSurvivesUnknownNeighbours() throws {
    let state = try decoded(
        #"{"visualTrial": {"steadySampling": true, "later": 3}, "somethingNew": 1}"#
    )

    #expect(state.visualTrial == VisualTrial(steadySampling: true))
}

@Test func theTrialLeavesSystemAudioAndPixelsAlone() {
    var state = RecordingState(callMode: true, visualRecordEnabled: false)
    let before = (state.recordsSystemAudio, state.recordsScreen, state.recordsScreenPixels)
    state.visualTrial = VisualTrial(steadySampling: true, keepUnreadAddressLocally: true)

    #expect(state.recordsSystemAudio == before.0)
    #expect(state.recordsScreen == before.1)
    #expect(state.recordsScreenPixels == before.2)
}

@Test func namingOnlyCheckedBrowserWindowsIsOffUnlessTheFileSaysTrue() throws {
    #expect(!VisualTrial.off.checkedBrowserWindows)
    for value in ["false", "1", #""true""#, "null", "[]", "{}"] {
        let state = try decoded(#"{"visualTrial": {"checkedBrowserWindows": \#(value)}}"#)
        #expect(state == RecordingState(), "\(value)")
    }
    let on = try decoded(#"{"visualTrial": {"checkedBrowserWindows": true}}"#)
    #expect(on.visualTrial == VisualTrial(checkedBrowserWindows: true))
    #expect(on != RecordingState())
    #expect(try decoded(String(decoding: JSONEncoder().encode(on), as: UTF8.self)) == on)
}

@Test func namingOnlyCheckedBrowserWindowsIsNoCaptureTrial() throws {
    #expect(!VisualTrial.off.recordsEvidence)
    #expect(!VisualTrial(checkedBrowserWindows: true).recordsEvidence)
    #expect(VisualTrial(steadySampling: true).recordsEvidence)
    #expect(VisualTrial(keepUnreadAddressLocally: true).recordsEvidence)
    var steady = RecordingState()
    steady.visualTrial.steadySampling = true
    let written = try #require(try encoded(steady)["visualTrial"] as? [String: Bool])
    #expect(written == ["steadySampling": true, "keepUnreadAddressLocally": false])
}
