import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallKit

private final class Changes: Sendable {
    private let states = OSAllocatedUnfairLock(initialState: [RecordingState]())
    func add(_ state: RecordingState) { states.withLock { $0.append(state) } }
    var all: [RecordingState] { states.withLock { $0 } }
}

private struct Rig {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    let changes = Changes()

    init(_ state: RecordingState?) throws {
        if let state { try control.write(state) }
    }

    func observe(every interval: TimeInterval = 0.05) -> RecordingObservation {
        control.observe(every: interval) { [changes] in changes.add($0) }
    }

    func lose() throws { try FileManager.default.removeItem(at: control.fileURL) }

    func save(_ text: String) throws {
        try Data(text.utf8).write(to: control.fileURL, options: .atomic)
    }

    func fields() throws -> [String: Any] {
        let data = try Data(contentsOf: control.fileURL)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func onDisk() throws -> RecordingState {
        try JSONDecoder().decode(RecordingState.self, from: Data(contentsOf: control.fileURL))
    }

    func finish() { try? FileManager.default.removeItem(at: control.dataDirectory) }
}

private let end = Date(timeIntervalSince1970: 4_000_000_000)

@Test(arguments: [
    RecordingState(paused: true), RecordingState(paused: true, pausedUntil: end),
    RecordingState(), RecordingState(callMode: true, visualRecordEnabled: false),
])
func aFileThatGoesMissingIsWrittenBackAsItWas(state: RecordingState) async throws {
    let rig = try Rig(state)
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }

    try rig.lose()
    #expect(try rig.control.read() == state)
    try await waitUntil { (try? rig.onDisk()) == state }

    #expect(try rig.onDisk() == state)
    try await Task.sleep(for: .milliseconds(200))
    #expect(rig.changes.all.isEmpty)
}

@Test(
    arguments: [
        RecordingState(paused: true, pausedUntil: end), RecordingState(visualRecordEnabled: false),
    ],
    ["{\"callMode\": true}", "{\"callMode\": true, \"paused\": null}"]
)
func valuesThatGoMissingAreFilledInAndTheRestIsKept(
    state: RecordingState,
    text: String
) async throws {
    let rig = try Rig(state)
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    var wanted = state
    wanted.callMode = true

    try rig.save(text)
    try await waitUntil { (try? rig.onDisk()) == wanted }

    #expect(try rig.onDisk() == wanted)
    #expect(rig.changes.all.allSatisfy { $0 == wanted })
}

@Test func atLaunchNothingIsGuessedOrWritten() async throws {
    let rig = try Rig(nil)
    defer { rig.finish() }
    try FileManager.default.createDirectory(
        at: rig.control.dataDirectory,
        withIntermediateDirectories: true
    )
    let observation = rig.observe()
    defer { observation.cancel() }

    #expect(observation.initial == .notSaved)
    try await Task.sleep(for: .milliseconds(200))
    #expect(!FileManager.default.fileExists(atPath: rig.control.fileURL.path))
    #expect(rig.changes.all.isEmpty)
}

@Test func aChangeToAnotherSwitchDoesNotAnswerForTheMissingOnes() throws {
    let rig = try Rig(nil)
    defer { rig.finish() }

    try rig.control.update { $0.callMode = true }
    let fields = try rig.fields()
    #expect(fields["callMode"] as? Bool == true)
    #expect(fields["paused"] == nil && fields["visualRecordEnabled"] == nil)

    let resumed = try rig.control.update { $0.paused = false }
    #expect(!resumed.paused && !resumed.pauseIsUnknown)
    #expect(!resumed.visualRecordEnabled && resumed.videoIsUnknown)
    #expect(try rig.fields()["visualRecordEnabled"] == nil)
    let filmed = try rig.control.update { $0.visualRecordEnabled = true }
    #expect(filmed.visualRecordEnabled && !filmed.videoIsUnknown)
    #expect(!filmed.microphoneEnabled && filmed.microphoneIsUnknown)
    #expect(try rig.fields()["microphone"] is NSNull)
    let heard = try rig.control.update { $0.microphoneEnabled = true }
    #expect(heard.recordsMicrophone && !heard.microphoneIsUnknown)
}

@Test(arguments: ["{}", nil])
func aPauseIsSavedWhenTheFileHasNoAnswer(text: String?) throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    try rig.lose()
    if let text { try rig.save(text) }

    try ProcessLock.withControlLock(in: rig.control.dataDirectory, timeout: 1) {
        #expect(throws: RecordingControlError.self) {
            try rig.control.update { $0.paused = false }
        }
        let state = try rig.control.update { $0.paused = true }
        #expect(state.paused)
    }
    #expect(try rig.fields()["paused"] as? Bool == true)
}

@Test func aPauseReadOnceIsRememberedBeforeTheNextCheck() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }

    try rig.control.write(RecordingState(paused: true))
    #expect(try rig.control.read().paused)
    try rig.lose()

    #expect(try rig.control.read() == RecordingState(paused: true))
}

@Test func anUnreadableFileThatThenDisappearsStaysPaused() throws {
    let rig = try Rig(RecordingState(callMode: true))
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }

    try rig.save("{not json")
    #expect(throws: RecordingControlError.self) { try rig.control.read() }
    try rig.lose()

    #expect(try rig.control.read() == .notSaved)
}

@Test(arguments: [RecordingControl.SaveStep.waiting, .changed, .saved])
func aPauseDuringTheRepairWins(step: RecordingControl.SaveStep) throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }
    try rig.lose()
    var paused = false

    _ = try? rig.control.repair { reached in
        guard reached == step, !paused else { return }
        paused = true
        #expect((try? rig.control.update { $0.paused = true })?.paused == true)
    }

    #expect(paused)
    #expect(try rig.onDisk().paused)
    #expect(try rig.control.read().paused)
}

@Test func aResumeAfterTheRepairIsKept() throws {
    let rig = try Rig(RecordingState(paused: true, pausedUntil: end))
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }
    try rig.lose()

    try rig.control.repair()
    #expect(try rig.onDisk() == RecordingState(paused: true, pausedUntil: end))
    try rig.control.update { $0.paused = false }
    try rig.control.repair()

    #expect(try rig.onDisk() == RecordingState())
}

@Test func aResumeWhileTheFileIsMissingIsSaved() throws {
    let rig = try Rig(RecordingState(paused: true))
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }
    try rig.lose()

    try rig.control.update { $0.paused = false }

    #expect(try rig.onDisk() == RecordingState())
}

@Test func aBusyLockDelaysTheRepairButNotAPause() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }
    try rig.lose()

    try ProcessLock.withControlLock(in: rig.control.dataDirectory, timeout: 1) {
        #expect(throws: (any Error).self) { try rig.control.repair() }
        #expect(!FileManager.default.fileExists(atPath: rig.control.fileURL.path))
        let state = try rig.control.update { $0.paused = true }
        #expect(state.paused)
    }

    #expect(try rig.onDisk() == RecordingState(paused: true))
}

@Test func aDataFolderThatWasThrownAwayIsNotMadeAgain() async throws {
    let rig = try Rig(RecordingState(paused: true))
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }

    try FileManager.default.removeItem(at: rig.control.dataDirectory)
    try await Task.sleep(for: .milliseconds(300))

    #expect(!FileManager.default.fileExists(atPath: rig.control.dataDirectory.path))
    #expect(try rig.control.read().paused)
}

@Test func onlyARunningCheckIsRemembered() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    do {
        let observation = rig.observe(every: 60)
        observation.cancel()
    }
    try rig.lose()

    #expect(try rig.control.read() == .notSaved)
}

@Test func aPauseJustSavedIsRememberedIfTheFileThenDisappears() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 60)
    defer { observation.cancel() }

    try rig.control.update(reaching: { _ in }) { $0.paused = true }
    try rig.lose()

    #expect(try rig.control.read() == RecordingState(paused: true))
}

@Test func twoObserversRepairTheFileOnceAndAgree() async throws {
    let state = RecordingState(paused: true, pausedUntil: end)
    let rig = try Rig(state)
    defer { rig.finish() }
    let first = rig.observe()
    let second = rig.observe()
    defer {
        first.cancel()
        second.cancel()
    }

    for _ in 0..<5 {
        try rig.lose()
        try await waitUntil { (try? rig.onDisk()) == state }
    }

    #expect(try rig.onDisk() == state)
    #expect(rig.changes.all.isEmpty)
}

@Test func anotherProcessChangingASwitchDoesNotEndThePause() async throws {
    let state = RecordingState(paused: true, pausedUntil: end)
    let rig = try Rig(state)
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    var other = RecordingState.notSaved
    other.callMode = true

    try rig.control.write(other)
    var wanted = state
    wanted.callMode = true
    try await waitUntil { (try? rig.onDisk()) == wanted }

    #expect(try rig.onDisk() == wanted)
}
