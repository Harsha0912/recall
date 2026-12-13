import Foundation
import RecallCore
import Testing
import os

@testable import RecallKit

private func tempFolder() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-control-tests-\(UUID().uuidString)")
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RecordingState] = []
    func add(_ state: RecordingState) { lock.withLock { states.append(state) } }
    var all: [RecordingState] { lock.withLock { states } }
}

@Test func noFileMeansTheDefaults() throws {
    let state = try RecordingControl(dataDirectory: tempFolder()).read()

    #expect(state == RecordingState())
    #expect(!state.paused && !state.callMode && state.visualRecordEnabled)
}

@Test func changesAreSavedPrivately() throws {
    let control = RecordingControl(dataDirectory: tempFolder())

    try control.update { $0.paused = true }
    try control.update { $0.callMode = true }

    let reread = try RecordingControl(dataDirectory: control.dataDirectory).read()
    #expect(reread == RecordingState(paused: true, callMode: true))
    let mode = try FileManager.default.attributesOfItem(atPath: control.fileURL.path)[
        .posixPermissions
    ]
    #expect((mode as? NSNumber)?.intValue == 0o600)
}

@Test func missingKeysTakeDefaultsAndABrokenFilePauses() throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    try FileManager.default.createDirectory(
        at: control.dataDirectory,
        withIntermediateDirectories: true
    )

    try Data(#"{"paused": true}"#.utf8).write(to: control.fileURL)
    #expect(try control.read() == RecordingState(paused: true))

    try Data("{not json".utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    #expect(control.currentOrPaused().paused)
}

@Test func anObserverSeesAChangeFromAnotherWriterWithinASecond() async throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try RecordingControl(dataDirectory: control.dataDirectory).update { $0.paused = true }
    try await waitFor { !seen.all.isEmpty }

    #expect(seen.all == [RecordingState(paused: true)])
}

@Test func anObserverSeesEachChangeWhetherTheFileIsReplacedOrRewritten() async throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try control.update { $0.paused = true }
    try await waitFor { seen.all.count == 1 }
    try Data(#"{"paused": false}"#.utf8).write(to: control.fileURL)
    try await waitFor { seen.all.count == 2 }
    try FileManager.default.removeItem(at: control.fileURL)
    try control.update { $0.paused = true }
    try await waitFor { seen.all.count == 3 }

    #expect(
        seen.all == [
            RecordingState(paused: true), RecordingState(), RecordingState(paused: true),
        ]
    )
}

@Test func aResumeDuringObserverSetupDoesNotHideTheNextPause() throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let paused = RecordingState(paused: true)
    try control.write(paused)
    var initial = true
    let (snapshot, poll) = RecordingControl.makePoll(
        read: {
            let state = try control.read()
            if initial {
                initial = false
                try control.write(RecordingState())
            }
            return state
        },
        stamp: control.fileStamp
    )

    #expect(snapshot == paused)
    #expect(try !control.read().paused)
    #expect(poll() == RecordingState())
    try control.write(paused)
    #expect(poll() == paused)
    try control.write(paused)
    #expect(poll() == nil)
}

@Test func anObserverKeepsTheSameStartingPauseAsItsPoll() throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState(paused: true))
    let observation = control.observe { _ in }
    defer { observation.cancel() }
    try control.write(RecordingState())
    #expect(observation.initial.paused)
    #expect(try !control.read().paused)
}

@Test func unavailableControlMetadataDoesNotHideChanges() {
    var state = RecordingState()
    let (_, poll) = RecordingControl.makePoll(read: { state }, stamp: { nil })
    #expect(poll() == nil)
    state.paused = true
    #expect(poll() == state)
    state.paused = false
    #expect(poll() == state)
}

@Test func retryDeliversARealPauseEvenWhenTheLastPollWasPaused() {
    let retry = OSAllocatedUnfairLock(initialState: false)
    let paused = RecordingState(paused: true)
    let (_, poll) = RecordingControl.makePoll(read: { paused }, stamp: { "same" }, retry: retry)
    #expect(poll() == nil)
    retry.withLock { $0 = true }
    #expect(poll() == paused)
    #expect(poll() == nil)
}

@Test func repeatedReadFailuresNotifyOnceAndRecoverToAnExplicitPause() {
    let retry = OSAllocatedUnfairLock(initialState: false)
    var unavailable = false
    let (_, poll) = RecordingControl.makePoll(
        read: {
            if unavailable { throw CocoaError(.fileReadUnknown) }
            return RecordingState(paused: true)
        },
        stamp: { "same" },
        retry: retry
    )
    #expect(poll() == nil)
    unavailable = true
    retry.withLock { $0 = true }
    #expect(poll() == .unreadable)
    retry.withLock { $0 = true }
    #expect(poll() == nil)
    #expect(poll() == nil)
    unavailable = false
    #expect(poll() == RecordingState(paused: true))
    #expect(poll() == nil)
}

@Test func anUnchangedControlFileSkipsReadsOnlyAfterSuccess() throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    var unavailable = false
    let (_, poll) = RecordingControl.makePoll(
        read: {
            if unavailable { throw CocoaError(.fileReadUnknown) }
            return try control.read()
        },
        stamp: control.fileStamp
    )

    #expect(poll() == nil)
    unavailable = true
    #expect(poll() == nil)
    try control.write(RecordingState(callMode: true))
    #expect(poll() == .unreadable)
    unavailable = false
    #expect(poll() == RecordingState(callMode: true))
}

@Test func switchesSayWhatEachRecorderShouldDo() {
    #expect(!RecordingState().recordsSystemAudio)
    #expect(RecordingState(callMode: true).recordsSystemAudio)
    #expect(!RecordingState(paused: true, callMode: true).recordsSystemAudio)
    #expect(RecordingState().recordsScreenPixels)
    #expect(!RecordingState(visualRecordEnabled: false).recordsScreenPixels)
    #expect(!RecordingState(paused: true).recordsScreenPixels)
}

@Test func aTimedPauseIsSavedAndAnyPauseOrResumeEndsIt() throws {
    let control = RecordingControl(dataDirectory: tempFolder())
    let end = Date(timeIntervalSince1970: 1_800_000_900)

    try control.update {
        $0.paused = true
        $0.pausedUntil = end
    }
    #expect(try control.read().pausedUntil == end)
    #expect(try control.read().timedPauseIsOver(at: end))

    try control.update { $0.paused = true }
    #expect(try control.read().pausedUntil == nil)
    #expect(try !control.read().timedPauseIsOver(at: end))
}
