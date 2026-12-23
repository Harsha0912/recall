import Foundation
import Testing

@testable import RecallCore

@Test func everySavedChoiceIsWrittenToTheFile() throws {
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    var state = RecordingState(
        paused: true,
        callMode: true,
        visualRecordEnabled: false,
        discardBuffersRequestedAt: time,
        pausedUntil: time
    )
    state.simulation = SimulationRequest(event: "sleep", requestedAt: time)
    state.request = AppRequest(kind: .quit, requestedAt: time)
    state.updateStop = UpdateStopRequest(
        launchID: UUID(),
        requestedAt: time,
        role: nil,
        enrollment: nil
    )
    state.visualTrial = VisualTrial(steadySampling: true)
    state.ownWindows = .whileMarking
    state.ownWindowsMore = true
    state.microphoneEnabled = false

    let data = try JSONEncoder().encode(state)
    let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(Set(fields.keys) == Set(RecordingState.CodingKeys.allCases.map(\.rawValue)))
    #expect(try JSONDecoder().decode(RecordingState.self, from: data) == state)
}
