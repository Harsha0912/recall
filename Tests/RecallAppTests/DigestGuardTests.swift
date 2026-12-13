import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

@Test func digestGuardStopsWhenTheDatabaseIsRemovedOrReplaced() throws {
    try withDigestFiles { watch, control, file in
        let removed = DigestRunGuard(database: watch, control: control)
        let replaced = DigestRunGuard(database: watch, control: control)
        #expect(!removed.shouldStop())
        #expect(!replaced.shouldStop())
        let original = file.appendingPathExtension("old")
        try FileManager.default.moveItem(at: file, to: original)
        #expect(removed.shouldStop())
        try Data().write(to: file)
        #expect(replaced.shouldStop())
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: original, to: file)
        #expect(removed.shouldStop())
        #expect(replaced.shouldStop())
        #expect(!DigestRunGuard(database: watch, control: control).shouldStop())
    }
}

@Test func digestGuardReadsCurrentControlAndKeepsStopsLocalToOneJob() throws {
    try withDigestFiles { watch, control, _ in
        let call = DigestRunGuard(database: watch, control: control)
        #expect(!call.shouldStop())
        try control.update { $0.callMode = true }
        #expect(call.shouldStop())
        try control.update { $0.callMode = false }
        #expect(call.shouldStop())
        let unreadable = DigestRunGuard(database: watch, control: control)
        #expect(!unreadable.shouldStop())
        try Data("bad json".utf8).write(to: control.fileURL)
        #expect(unreadable.shouldStop())
        try control.write(RecordingState())
        #expect(unreadable.shouldStop())
        let cancelled = DigestRunGuard(database: watch, control: control)
        let copy = cancelled
        cancelled.stop()
        #expect(copy.shouldStop())
        #expect(!DigestRunGuard(database: watch, control: control).shouldStop())
    }
}

private func withDigestFiles(_ test: (DatabaseFileWatch, RecordingControl, URL) throws -> Void)
    throws
{
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent(RecallDatabase.fileName)
    try Data().write(to: file)
    let watch = try #require(DatabaseFileWatch(dataDirectory: directory))
    try test(watch, RecordingControl(dataDirectory: directory), file)
}
