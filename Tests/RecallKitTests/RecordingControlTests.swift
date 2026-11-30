import Foundation
import RecallCore
import RecallKit
import Testing

private func tempFolder() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-control-tests-\(UUID().uuidString)")
}

/// Thread-safe box the observer callback can write into.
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

    // A second value, like the CLI writing while the app watches.
    try RecordingControl(dataDirectory: control.dataDirectory).update { $0.paused = true }
    for _ in 0..<20 where seen.all.isEmpty {
        try await Task.sleep(for: .milliseconds(50))
    }

    #expect(seen.all == [RecordingState(paused: true)])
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

    // What `recall pause` and POST /v1/control write.
    try control.update { $0.paused = true }
    #expect(try control.read().pausedUntil == nil)
    #expect(try !control.read().timedPauseIsOver(at: end))
}
