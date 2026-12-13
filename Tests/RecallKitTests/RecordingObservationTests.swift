import Foundation
import RecallCore
import RecallTestSupport
import Testing
import os

@testable import RecallKit

private struct ControlChanges: Sendable {
    private let states = OSAllocatedUnfairLock(initialState: [RecordingState]())
    private let arrival = DispatchSemaphore(value: 0)

    func record(_ state: RecordingState) {
        states.withLock { $0.append(state) }
        arrival.signal()
    }

    func next() -> RecordingState? {
        guard arrival.wait(timeout: .now() + 3) == .success else { return nil }
        return states.withLock { $0.removeFirst() }
    }
}

@Test func anObserverKeepsItsStartingPauseAcrossAnImmediateResume() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let paused = RecordingState(paused: true)
    try control.write(paused)
    let changes = ControlChanges()
    let observation = control.observe(every: 0.05) { changes.record($0) }
    defer { observation.cancel() }

    try control.write(RecordingState())
    #expect(changes.next() == RecordingState())
    #expect(observation.initial == paused)
    try control.write(paused)
    #expect(changes.next() == paused)
}

@Test func aConflictingRereadRedeliversThePauseWithoutAFileChange() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let paused = RecordingState(paused: true)
    try control.write(paused)
    let changes = ControlChanges()
    let observation = control.observe(every: 0.05) { changes.record($0) }
    defer { observation.cancel() }

    observation.recheckIfDifferent(from: RecordingState())
    #expect(changes.next() == paused)
    try control.write(RecordingState())
    #expect(changes.next() == RecordingState())
}

@Test func anExplicitPauseAfterReadFailuresIsDeliveredBeforeResume() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let changes = ControlChanges()
    let observation = control.observe(every: 0.05) { changes.record($0) }
    defer { observation.cancel() }

    try Data("{".utf8).write(to: control.fileURL, options: .atomic)
    #expect(changes.next() == .unreadable)
    #expect(throws: RecordingControlError.self) { try control.read() }
    let paused = RecordingState(paused: true)
    try control.write(paused)
    #expect(changes.next() == paused)
    try control.write(RecordingState())
    #expect(changes.next() == RecordingState())
}
