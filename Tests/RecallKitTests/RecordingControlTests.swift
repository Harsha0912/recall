import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RecordingState] = []
    func add(_ state: RecordingState) { lock.withLock { states.append(state) } }
    var all: [RecordingState] { lock.withLock { states } }
}

@Test func noFileMeansTheSwitchesAreUnknown() throws {
    let state = try RecordingControl(dataDirectory: temporaryFolder()).read()

    #expect(state == .notSaved)
    #expect(state.paused && !state.callMode && !state.visualRecordEnabled)
}

@Test func anInaccessibleControlFolderCannotResumeRecording() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    let files = FileManager.default
    let folder = control.dataDirectory
    try control.write(RecordingState(paused: true))
    defer {
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? files.removeItem(at: folder)
    }

    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
    #expect(throws: RecordingControlError.self) { try control.read() }
    #expect(control.currentOrPaused().paused)
}

@Test func aDanglingAncestorCannotResumeRecordingInAMissingSubfolder() throws {
    let ancestor = temporaryFolder()
    let control = RecordingControl(dataDirectory: ancestor.appendingPathComponent("a/b/data"))
    #expect(try control.read() == .notSaved)

    try FileManager.default.createSymbolicLink(at: ancestor, withDestinationURL: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: ancestor) }
    #expect(throws: RecordingControlError.self) { try control.read() }
    #expect(control.currentOrPaused().paused)
}

@Test func anInvalidControlParentCannotResumeRecording() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    try Data().write(to: control.dataDirectory)
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }

    #expect(throws: RecordingControlError.self) { try control.read() }
    #expect(control.currentOrPaused().paused)
}

@Test func changesAreSavedPrivately() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())

    try control.write(RecordingState())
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
    let control = RecordingControl(dataDirectory: temporaryFolder())
    try FileManager.default.createDirectory(
        at: control.dataDirectory,
        withIntermediateDirectories: true
    )

    try Data(#"{"paused": true}"#.utf8).write(to: control.fileURL)
    let saved = try control.read()
    #expect(saved.paused && !saved.pauseIsUnknown)
    #expect(!saved.visualRecordEnabled && saved.videoIsUnknown)

    try Data("{not json".utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    #expect(control.currentOrPaused().paused)
}

@Test(arguments: ["{not json", "", "{\"paused\": \"yes\"}", "folder", "missing link", "unreadable"])
func noBrokenControlFileMessageSuggestsDeletingIt(problem: String) throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    let files = FileManager.default
    defer { try? files.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState(paused: true))
    switch problem {
    case "folder":
        try files.removeItem(at: control.fileURL)
        try files.createDirectory(at: control.fileURL, withIntermediateDirectories: false)
    case "missing link":
        try files.removeItem(at: control.fileURL)
        try files.createSymbolicLink(at: control.fileURL, withDestinationURL: temporaryFolder())
    case "unreadable":
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: control.fileURL.path)
    default: try Data(problem.utf8).write(to: control.fileURL)
    }
    let uses: [() throws -> Void] = [
        { _ = try control.read() }, { try control.update { $0.callMode = true } },
    ]
    for use in uses {
        let error = try #require(throws: RecordingControlError.self) { try use() }
        let message = String(describing: error)
        #expect(message.contains("Quit Recall from its menu"))
        #expect(message.contains("Do not delete it"))
        let rest = message.replacingOccurrences(of: "Do not delete it", with: "").lowercased()
        for advice in ["delete", "remove the", "reset", "defaults"] {
            #expect(!rest.contains(advice), "\(message)")
        }
    }
    #expect(control.currentOrPaused().paused)
}

@Test func theRepairForABrokenControlFileKeepsEverySwitchOff() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    try Data("{not json".utf8).write(to: control.fileURL)
    let error = try #require(throws: RecordingControlError.self) { try control.read() }
    let message = String(describing: error)
    let start = try #require(message.range(of: "holding only "))
    let end = try #require(message.range(of: "}", range: start.upperBound..<message.endIndex))

    try Data(message[start.upperBound..<end.upperBound].utf8).write(to: control.fileURL)
    let repaired = try control.read()
    #expect(repaired.paused && !repaired.pauseIsUnknown)
    #expect(!repaired.visualRecordEnabled && repaired.videoIsUnknown)
    #expect(!repaired.callMode)
}

@Test func anObserverSeesAChangeFromAnotherWriterWithinASecond() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    try control.write(RecordingState())
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try RecordingControl(dataDirectory: control.dataDirectory).update { $0.paused = true }
    try await waitFor { !seen.all.isEmpty }

    #expect(seen.all == [RecordingState(paused: true)])
}

@Test func anObserverSeesEachChangeWhetherTheFileIsReplacedOrRewritten() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try control.update { $0.paused = true }
    try await waitFor { seen.all.count == 1 }

    let size = try Data(contentsOf: control.fileURL).count
    var rewrite = Data(#"{"paused": false, "visualRecordEnabled": true}"#.utf8)
    try #require(rewrite.count <= size)
    rewrite.append(Data(repeating: 0x20, count: size - rewrite.count))
    let file = try FileHandle(forWritingTo: control.fileURL)
    try file.write(contentsOf: rewrite)
    try file.close()
    try await waitFor { seen.all.count == 2 }

    let replacement = RecordingState(paused: true, callMode: true)
    try control.write(replacement)
    try await waitFor { seen.all.count == 3 }

    #expect(seen.all == [RecordingState(paused: true), RecordingState(), replacement])
}

@Test func anObserverPausesWhenAReadableControlBecomesInaccessible() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try FileManager.default.setAttributes(
        [.posixPermissions: 0],
        ofItemAtPath: control.fileURL.path
    )
    try await waitFor(within: 2) { !seen.all.isEmpty }
    #expect(seen.all == [.unreadable])

    try FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: control.fileURL.path
    )
    try await waitFor(within: 2) { seen.all.count == 2 }
    #expect(seen.all == [.unreadable, RecordingState()])
}

@Test(arguments: [false, true])
func anObserverPausesWhenAMissingFolderBecomesAnInvalidPath(danglingLink: Bool) async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    if danglingLink {
        try FileManager.default.createSymbolicLink(
            at: control.dataDirectory,
            withDestinationURL: temporaryFolder()
        )
    } else {
        try Data().write(to: control.dataDirectory)
    }
    try await waitFor(within: 2) { !seen.all.isEmpty }
    #expect(seen.all == [.unreadable])

    try FileManager.default.removeItem(at: control.dataDirectory)
    try await waitFor(within: 2) { seen.all.count == 2 }
    #expect(seen.all == [.unreadable, .notSaved])
}

@Test func anObserverPausesWhenADanglingLinkReplacesAMissingControl() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    let files = FileManager.default
    try files.createDirectory(at: control.dataDirectory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: control.dataDirectory) }
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    let target = control.dataDirectory.appendingPathComponent("target")
    try files.createSymbolicLink(at: control.fileURL, withDestinationURL: target)
    #expect(control.currentOrPaused().paused)
    try await waitFor(within: 2) { !seen.all.isEmpty }
    #expect(seen.all == [.unreadable])

    try Data("{}".utf8).write(to: target)
    try await waitFor(within: 2) { seen.all.count == 2 }
    #expect(seen.all == [.unreadable, .notSaved])
}

@Test func aFailedInitialReadRecoversWithoutAControlFileWrite() async throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    try FileManager.default.setAttributes(
        [.posixPermissions: 0],
        ofItemAtPath: control.fileURL.path
    )
    #expect(throws: RecordingControlError.self) { try control.read() }
    let seen = Seen()
    let observation = control.observe(every: 0.1) { seen.add($0) }
    defer { observation.cancel() }

    try FileManager.default.setAttributes(
        [.posixPermissions: 0o600],
        ofItemAtPath: control.fileURL.path
    )
    try await waitFor(within: 2) { !seen.all.isEmpty }
    #expect(seen.all == [RecordingState()])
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
    let control = RecordingControl(dataDirectory: temporaryFolder())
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

@Test func theMicrophoneStaysOnForEveryoneWhoNeverChose() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    #expect(try control.read().microphoneEnabled)
    #expect(try !String(contentsOf: control.fileURL, encoding: .utf8).contains("microphone"))
    try control.update { $0.callMode = true }
    #expect(try !String(contentsOf: control.fileURL, encoding: .utf8).contains("microphone"))
}

@Test func theMicrophoneChoiceSurvivesEveryOtherChange() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    try control.update { $0.microphoneEnabled = false }
    let changes: [(inout RecordingState) -> Void] = [
        { $0.paused = true }, { $0.paused = false }, { $0.callMode = true },
        { $0.visualRecordEnabled = false }, { $0.visualRecordEnabled = true },
        { $0.visualTrial.steadySampling = true }, { $0.ownWindows = .always },
    ]
    for change in changes {
        try control.update(change)
        let saved = try RecordingControl(dataDirectory: control.dataDirectory).read()
        #expect(!saved.microphoneEnabled && !saved.recordsMicrophone)
    }
    try control.update { $0.microphoneEnabled = true }
    #expect(try control.read().recordsMicrophone)
}

@Test func aLostFileLeavesTheMicrophoneOffUntilSomeoneChooses() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    #expect(try !control.read().microphoneEnabled)
    try control.update { $0.paused = false }
    #expect(try !control.read().recordsMicrophone)
    let filmed = try control.update { $0.visualRecordEnabled = true }
    #expect(filmed.visualRecordEnabled && !filmed.microphoneEnabled)
    #expect(try !control.read().microphoneEnabled)
    #expect(try control.update { $0.microphoneEnabled = true }.recordsMicrophone)
}

@Test func aNewInstallStartsWithTheMicrophoneOn() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.update { $0.paused = true }
    let ready = try control.update {
        $0.useNewInstallDefaults()
        $0.paused = false
    }
    #expect(ready == RecordingState())
    #expect(ready.recordsMicrophone)
}

@Test(arguments: [#""no""#, "1", "{}"])
func anUnreadableMicrophoneChoicePausesLikeTheOtherSwitches(value: String) throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let text = #"{"paused": false, "visualRecordEnabled": true, "microphone": \#(value)}"#
    try Data(text.utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    let state = control.currentOrPaused()
    #expect(state.paused && !state.microphoneEnabled && !state.recordsMicrophone)
}

@Test func anOlderHelperCannotTurnTheMicrophoneBackOnWhileRecallRuns() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let observation = control.observe { _ in }
    defer { observation.cancel() }
    try control.update { $0.microphoneEnabled = false }
    try Data(#"{"paused": false, "callMode": true, "visualRecordEnabled": true}"#.utf8)
        .write(to: control.fileURL)
    let seen = try control.read()
    #expect(seen.callMode && !seen.microphoneEnabled)
    try control.repair()
    let other = try JSONDecoder().decode(
        RecordingState.self,
        from: Data(contentsOf: control.fileURL)
    )
    #expect(other.callMode && !other.microphoneEnabled)
}

@Test func turningTheMicrophoneOnCountsAsRecordingMore() {
    var off = RecordingState()
    off.microphoneEnabled = false
    #expect(RecordingState().recordsMore(than: off))
    #expect(!off.recordsMore(than: RecordingState()))
    var away = RecordingState()
    away.isAway = true
    #expect(!away.recordsMicrophone && !RecordingState(paused: true).recordsMicrophone)
}

@Test func aChoiceAnOlderRecallDropsWhileThisOneIsClosedIsGone() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    try control.update { $0.microphoneEnabled = false }
    try Data(#"{"paused": false, "callMode": false, "visualRecordEnabled": true}"#.utf8)
        .write(to: control.fileURL)
    #expect(try control.read().microphoneEnabled)
}

@Test func aLostMicrophoneChoiceStaysLostAfterVideoIsChosenAndReopening() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.update { $0.paused = false }
    try control.update { $0.visualRecordEnabled = true }
    let saved = try JSONDecoder().decode(
        RecordingState.self,
        from: Data(contentsOf: control.fileURL)
    )
    #expect(saved.microphoneIsUnknown && !saved.microphoneEnabled && !saved.videoIsUnknown)
    try control.update { $0.callMode = true }
    #expect(try control.read().microphoneIsUnknown)
    #expect(try !control.update { $0.microphoneEnabled = false }.microphoneIsUnknown)
}

@Test func theSavedSwitchIsSeenAtTheNextPieceOfSound() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let pause = SavedPause(control: control)
    #expect(!pause.isPaused && !pause.isMicrophoneOff)
    try control.update { $0.microphoneEnabled = false }
    #expect(pause.isMicrophoneOff && !pause.isPaused)
    try control.update { $0.microphoneEnabled = true }
    #expect(!pause.isMicrophoneOff)
    try control.update { $0.paused = true }
    #expect(pause.isMicrophoneOff && pause.isPaused)
}

@Test(arguments: [nil, true, false])
func aFailedReadNeverChangesTheMicrophone(choice: Bool?) throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    var saved = RecordingState()
    if let choice { saved.microphoneEnabled = choice }
    try control.write(saved)
    let good = try Data(contentsOf: control.fileURL)
    for readsFirst in [true, false] {
        try (readsFirst ? good : Data("{".utf8)).write(to: control.fileURL)
        let observation = control.observe(every: 600) { _ in }
        defer { observation.cancel() }
        try Data("{".utf8).write(to: control.fileURL)
        #expect(throws: RecordingControlError.self) { try control.read() }
        #expect(!control.currentOrPaused().microphoneEnabled)
        try good.write(to: control.fileURL)
        #expect(try control.read() == saved)
        try control.repair()
        #expect(try Data(contentsOf: control.fileURL) == good)
    }
}

@Test func aFileThatIsGoneAfterAFailedFirstReadLeavesTheMicrophoneOff() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    try Data("{".utf8).write(to: control.fileURL)
    let observation = control.observe(every: 600) { _ in }
    defer { observation.cancel() }
    try FileManager.default.removeItem(at: control.fileURL)
    #expect(try control.read() == .notSaved)
    #expect(try !control.update { $0.paused = false }.recordsMicrophone)
}

@Test(arguments: [nil, #"{"paused": true}"#])
func aFailedReadAndThenALostFileSettlesWithoutWriting(text: String?) throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let observation = control.observe(every: 600) { _ in }
    defer { observation.cancel() }
    try Data("{".utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    try FileManager.default.removeItem(at: control.fileURL)
    if let text { try Data(text.utf8).write(to: control.fileURL) }

    for _ in 0..<2 {
        let state = try control.repair()
        #expect(state.paused && state.microphoneIsUnknown && !state.microphoneEnabled)
        #expect((try? String(contentsOf: control.fileURL, encoding: .utf8)) == text)
    }
    #expect(try !control.update { $0.paused = false }.recordsMicrophone)
}

@Test func aChosenMicrophoneSurvivesAFailedReadAndALostFile() throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    let observation = control.observe(every: 600) { _ in }
    defer { observation.cancel() }
    try control.update { $0.microphoneEnabled = false }
    try Data("{".utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    try Data("{}".utf8).write(to: control.fileURL)
    let state = try control.repair()
    #expect(!state.microphoneEnabled && !state.microphoneIsUnknown)
    let written = try Data(contentsOf: control.fileURL)
    try control.repair()
    #expect(try Data(contentsOf: control.fileURL) == written)
}

@Test(arguments: [nil, false])
func aWholeFileThatComesBackIsTrusted(choice: Bool?) throws {
    let control = RecordingControl(dataDirectory: temporaryFolder())
    defer { try? FileManager.default.removeItem(at: control.dataDirectory) }
    try control.write(RecordingState())
    if let choice { try control.update { $0.microphoneEnabled = choice } }
    let good = try Data(contentsOf: control.fileURL)
    let observation = control.observe(every: 600) { _ in }
    defer { observation.cancel() }
    try Data("{".utf8).write(to: control.fileURL)
    #expect(throws: RecordingControlError.self) { try control.read() }
    try FileManager.default.removeItem(at: control.fileURL)
    #expect(try !control.read().microphoneEnabled)
    try good.write(to: control.fileURL)
    #expect(try control.repair().recordsMicrophone == (choice ?? true))
    #expect(try Data(contentsOf: control.fileURL) == good)
}
