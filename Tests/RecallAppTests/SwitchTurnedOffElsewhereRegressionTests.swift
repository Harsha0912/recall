import Foundation
import RecallCore
import RecallKit
import RecallTestSupport
import Testing

@testable import RecallApp

@MainActor
@Test func aSwitchTurnedOffSomewhereElseIsNotTurnedBackOn() throws {
    let switches: [(ControlAction, WritableKeyPath<RecordingState, Bool>)] = [
        (.toggleMicrophone, \.microphoneEnabled),
        (.toggleVisualRecord, \.visualRecordEnabled),
        (.toggleSteadySampling, \.visualTrial.steadySampling),
        (.toggleKeepUnreadAddressLocally, \.visualTrial.keepUnreadAddressLocally),
    ]
    for (action, isOn) in switches {
        let control = RecordingControl(dataDirectory: temporaryFolder("recall-switch-elsewhere"))
        defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
        var saved = RecordingState()
        saved[keyPath: isOn] = true
        try control.write(saved)
        let controller = AppController(control: control)
        try #require(controller.state.control[keyPath: isOn])
        try control.update { $0[keyPath: isOn] = false }

        try controller.perform(action)

        #expect(try !control.read()[keyPath: isOn], "\(action)")
        #expect(!controller.state.control[keyPath: isOn], "\(action)")
    }
}
