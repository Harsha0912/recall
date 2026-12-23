import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallTestSupport
import Testing
import os

@testable import RecallKit

private final class Rig: Sendable {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    private let states = OSAllocatedUnfairLock(initialState: [RecordingState]())

    init(_ state: RecordingState) throws { try control.write(state) }

    var changes: [RecordingState] { states.withLock { $0 } }

    func observe(every interval: TimeInterval = 0.05) -> RecordingObservation {
        control.observe(every: interval) { [states] state in states.withLock { $0.append(state) } }
    }

    func allowSaving(_ allowed: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: allowed ? 0o700 : 0o500],
            ofItemAtPath: control.dataDirectory.path
        )
    }

    func onDisk() throws -> RecordingState {
        try JSONDecoder().decode(RecordingState.self, from: Data(contentsOf: control.fileURL))
    }

    func overwrite(_ state: RecordingState) throws {
        let file = try FileHandle(forWritingTo: control.fileURL)
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: JSONEncoder().encode(state))
        try file.close()
    }

    func failToPause(until end: Date? = nil) {
        let error = #expect(throws: RecordingControlError.self) {
            try control.update {
                $0.paused = true
                $0.pausedUntil = end
            }
        }
        #expect(error?.isPausedAnyway == true)
        #expect(error?.description.contains("Recall is paused, but could not save") == true)
    }

    func finish() {
        try? allowSaving(true)
        try? FileManager.default.removeItem(at: control.dataDirectory)
    }
}

private let end = Date(timeIntervalSince1970: 4_000_000_000)

@Test(arguments: [nil, end])
func aPauseThatCannotBeSavedHoldsAndIsSavedLater(until: Date?) async throws {
    let rig = try Rig(RecordingState(callMode: true))
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    try rig.allowSaving(false)

    rig.failToPause(until: until)

    let held = try rig.control.read()
    #expect(held.paused && held.pauseIsUnsaved && held.pausedUntil == until && held.callMode)
    try await waitUntil { !rig.changes.isEmpty }
    try await Task.sleep(for: .milliseconds(300))
    #expect(rig.changes == [held])
    #expect(try !rig.onDisk().paused)

    try rig.allowSaving(true)
    let saved = RecordingState(paused: true, callMode: true, pausedUntil: until)
    try await waitUntil { rig.changes.last == saved }
    #expect(try rig.onDisk() == saved)
    #expect(rig.changes.allSatisfy { $0.paused })
    #expect(!rig.control.holdsUnsavedPause)
}

@Test func aRecorderThatRemembersRecordingSeesTheHeldPauseAndItsEnd() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    let pause = SavedPause(control: rig.control)
    #expect(!pause.isPaused)
    #expect(!pause.isPaused)
    let stamp = rig.control.fileStamp()
    try rig.allowSaving(false)

    rig.failToPause()

    #expect(rig.control.fileStamp() == stamp)
    #expect(pause.isPaused)
    try rig.control.update { $0.paused = false }
    #expect(rig.control.fileStamp() == stamp)
    #expect(!pause.isPaused)
}

@Test func eachHeldPauseIsReportedOnceEvenWhenItEndsAtOnce() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    let pause = SavedPause(control: rig.control)
    let reports = OSAllocatedUnfairLock(initialState: [RecordingState]())
    pause.onPause { state in reports.withLock { $0.append(state) } }
    #expect(!pause.isPaused)
    #expect(!pause.isPaused)
    try rig.allowSaving(false)

    for count in 1...3 {
        rig.failToPause()
        #expect(pause.isPaused)
        #expect(pause.isPaused)
        #expect(reports.withLock { $0.count } == count)
        try rig.control.update { $0.paused = false }
        #expect(!pause.isPaused)
    }
    #expect(reports.withLock { $0 }.allSatisfy { $0.paused })
    #expect(reports.withLock { $0.count } == 3)
}

@Test func recordersHearAboutItAtOnce() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)

    rig.failToPause()

    try await waitUntil { !rig.changes.isEmpty }
    #expect(rig.changes.last?.paused == true)
}

@Test func aResumeWhileTheObserverIsReadingIsStillHeard() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let states = OSAllocatedUnfairLock(initialState: [RecordingState]())
    let resumed = OSAllocatedUnfairLock(initialState: false)
    let observation = rig.control.observeReads(
        every: 0.05,
        afterRead: {
            guard let last = LastRecordingState.watched(rig.control.fileURL), let hold = last.hold
            else { return }
            resumed.withLock { $0 = true }
            last.release(hold)
        },
        onRead: { state in states.withLock { $0.append(state ?? .unreadable) } }
    )
    defer { observation.cancel() }
    try rig.allowSaving(false)

    rig.failToPause()

    try await waitUntil { states.withLock { $0.last } == RecordingState() }
    #expect(resumed.withLock { $0 })
    #expect(states.withLock { $0.first }?.paused == true)
    #expect(states.withLock { $0.last } == RecordingState())
}

@Test func anOldRecordingValueDoesNotEndIt() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()

    try rig.overwrite(RecordingState(callMode: true))
    try await Task.sleep(for: .milliseconds(300))

    let state = try rig.control.read()
    #expect(state.paused && state.callMode)
    #expect(rig.changes.allSatisfy { $0.paused })
    try rig.allowSaving(true)
    let saved = RecordingState(paused: true, callMode: true)
    try await waitUntil { (try? rig.onDisk()) == saved }
    #expect(try rig.onDisk() == saved)
}

@Test(arguments: [true, false])
func aFileThatGoesMissingDoesNotEndIt(observedRecording: Bool) async throws {
    let rig = try Rig(RecordingState(visualRecordEnabled: observedRecording))
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()

    try rig.allowSaving(true)
    try? FileManager.default.removeItem(at: rig.control.fileURL)
    let saved = RecordingState(paused: true, visualRecordEnabled: observedRecording)
    try await waitUntil { (try? rig.onDisk()) == saved }

    #expect(try rig.onDisk() == saved)
    #expect(rig.changes.allSatisfy { $0.paused })
}

@Test func anUnreadableFileThatReadsAsRecordingLaterDoesNotEndIt() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    try Data("{not json".utf8).write(to: rig.control.fileURL)

    rig.failToPause()
    try rig.control.write(RecordingState())

    #expect(try rig.control.read().paused)
    try await waitUntil { (try? rig.onDisk())?.paused == true }
    #expect(try rig.onDisk().paused)
}

@Test func resumingEndsItEvenWhenNothingCanBeSaved() async throws {
    let rig = try Rig(RecordingState(callMode: true))
    defer { rig.finish() }
    let observation = rig.observe()
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()
    try await waitUntil { rig.changes.last?.paused == true }

    let resumed = try rig.control.update { $0.paused = false }

    #expect(resumed == RecordingState(callMode: true))
    #expect(try rig.control.read() == resumed)
    try await waitUntil { rig.changes.last == resumed }
    #expect(rig.changes.last == resumed)
}

@Test func resumingAfterItWasSavedEndsIt() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()
    try await waitUntil { !rig.changes.isEmpty }
    try rig.allowSaving(true)

    try rig.control.update { $0.paused = false }

    #expect(try rig.control.read() == RecordingState())
    #expect(try rig.onDisk() == RecordingState())
}

@Test func anotherSwitchThatCannotBeSavedDoesNotPauseOrResume() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)

    #expect(throws: (any Error).self) { try rig.control.update { $0.callMode = true } }
    #expect(try rig.control.read() == RecordingState())
    rig.failToPause()
    #expect(throws: (any Error).self) { try rig.control.update { $0.callMode = true } }
    #expect(try rig.control.read().paused)
}

@Test func aShorterPauseDoesNotReplaceASavedLongerOne() throws {
    let rig = try Rig(RecordingState(paused: true))
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)

    #expect(throws: (any Error).self) { try rig.control.update { $0.pause(until: end) } }

    #expect(try rig.control.read() == RecordingState(paused: true))
    #expect(!rig.control.holdsUnsavedPause)
}

@Test func aProcessThatOnlyWritesFailsClearly() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    try rig.allowSaving(false)

    let error = #expect(throws: (any Error).self) {
        try rig.control.update { $0.paused = true }
    }

    #expect((error as? RecordingControlError)?.isPausedAnyway != true)
    #expect(try !rig.control.read().paused)
}

@Test func keepingTheLongerPauseDoesNotShortenAHeldOne() throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()

    #expect(throws: (any Error).self) {
        try rig.control.update { if !$0.paused { $0.pause(until: end) } }
    }
    #expect(try rig.control.read().pausedUntil == nil)

    #expect(throws: (any Error).self) { try rig.control.update { $0.pause(until: end) } }
    #expect(try rig.control.read().pausedUntil == end)
}

@Test func aResumeDuringARetryIsNotOverwritten() async throws {
    let rig = try Rig(RecordingState())
    defer { rig.finish() }
    let observation = rig.observe(every: 600)
    defer { observation.cancel() }
    try rig.allowSaving(false)
    rig.failToPause()
    try await waitUntil { !rig.changes.isEmpty }
    try rig.allowSaving(true)
    var resumed = false

    try rig.control.repair { step in
        guard case .changed = step, !resumed else { return }
        resumed = true
        if let last = LastRecordingState.watched(rig.control.fileURL), let hold = last.hold {
            last.release(hold)
        }
    }

    #expect(resumed)
    #expect(try rig.onDisk() == RecordingState())
    #expect(try rig.control.read() == RecordingState())
}
