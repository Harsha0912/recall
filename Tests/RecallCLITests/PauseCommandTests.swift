import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallCLI

@Test func pausingFailsClearlyWhenItCannotBeSaved() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("pause-\(UUID().uuidString)")
    let control = RecordingControl(dataDirectory: folder)
    try control.write(RecordingState())
    func allowSaving(_ allowed: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: allowed ? 0o700 : 0o500],
            ofItemAtPath: folder.path
        )
    }
    defer {
        try? allowSaving(true)
        try? FileManager.default.removeItem(at: folder)
    }
    try allowSaving(false)

    let error = #expect(throws: PauseNotSaved.self) {
        try PauseCommand.parse(["--data-dir", folder.path]).run()
    }

    #expect(error?.description.hasPrefix("Could not pause Recall") == true)
    #expect(try !control.read().paused)
    try allowSaving(true)
    try PauseCommand.parse(["--data-dir", folder.path]).run()
    #expect(try control.read().paused)
}

@Test func pausingWithAnUnreadableFileDoesNotSayItMayBeRecording() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("pause-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{not json".utf8)
        .write(to: folder.appendingPathComponent(RecordingControl.fileName))

    let error = #expect(throws: PauseNotSaved.self) {
        try PauseCommand.parse(["--data-dir", folder.path]).run()
    }

    #expect(error?.description.contains("stays paused") == true)
    #expect(error?.description.contains("may still be recording") == false)
}
