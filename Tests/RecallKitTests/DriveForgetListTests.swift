import Foundation
import RecallDrive
import RecallStorage
import Testing

@testable import RecallKit

@Test func driveForgetMutationsRequireTheSameLock() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let lock = folder.appendingPathComponent(ProcessLock.driveForget.fileName)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let queue = folder.appendingPathComponent(DriveForgetList.fileName)
    try Data("old.enc\n".utf8).write(to: queue)

    #expect(throws: StorageError.self) { try DriveForgetList.add(["new.enc"], in: folder) }
    #expect(throws: StorageError.self) { try DriveForgetList.remove(["old.enc"], in: folder) }
    #expect(try DriveForgetList.loadPending(in: folder) == ["old.enc"])
}

@Test func driveForgetPreservesConcurrentRequestsAcrossAcknowledgement() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try DriveForgetList.add(["done.enc", "retry.enc"], in: folder)
    let additions = (0..<6).map { "new-\($0).enc" }
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try DriveForgetList.remove(["done.enc"], in: folder) }
        for name in additions {
            group.addTask { try DriveForgetList.add([name], in: folder) }
        }
        try await group.waitForAll()
    }

    let expected = Set(additions + ["retry.enc"])
    #expect(try DriveForgetList.loadPending(in: folder) == expected)
    try DriveForgetList.remove(expected, in: folder)
    #expect(try DriveForgetList.loadPending(in: folder).isEmpty)
}

@Test(arguments: [Data("retry.enc\n".utf8) + Data([0xff]), Data("retry.enc\ntruncated".utf8)])
func driveForgetReadFailurePreservesQueueAndStopsBackup(_ malformed: Data) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let queue = folder.appendingPathComponent(DriveForgetList.fileName)
    try GoogleDriveSwitch.set(true, in: folder)
    try malformed.write(to: queue)
    let drive = ScriptedDrive([])
    let archiver = MediaArchiver(
        drive: DriveClient(transport: drive, accessToken: { "t" }),
        mediaFolder: MediaFolder(dataDirectory: folder)
    )

    #expect(throws: CocoaError.self) { try DriveForgetList.add(["new.enc"], in: folder) }
    #expect(throws: CocoaError.self) { try DriveForgetList.remove(["done.enc"], in: folder) }
    await #expect(throws: CocoaError.self) { try await archiver.forgetPending() }
    await #expect(throws: CocoaError.self) {
        try await archiver.backUp(database, finishedBefore: .distantFuture)
    }
    #expect(throws: CocoaError.self) { try DriveForgetList.turnOffIfEmpty(in: folder) }
    #expect(GoogleDriveSwitch.isOn(in: folder))
    #expect(drive.calls.isEmpty)
    #expect(try Data(contentsOf: queue) == malformed)
}

@Test func driveRecoveryPreservesLaterRequestsAndRejectsCorruption() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try GoogleDriveSwitch.set(true, in: folder)
    let queue = folder.appendingPathComponent(DriveForgetList.fileName)
    let recovery = folder.appendingPathComponent(DriveForgetList.recoveryFileName)
    func recover(_ name: String) throws {
        try Data([0xff]).write(to: queue)
        #expect(throws: (any Error).self) {
            try DriveForgetList.addIfEnabled([name], in: folder)
        }
        try Data().write(to: queue)
    }
    try recover("first.enc")
    let first = try DriveForgetList.snapshot(in: folder)
    #expect(first.contains("first.enc"))
    try recover("late.enc")
    try DriveForgetList.acknowledge(first, in: folder)
    let remaining = try DriveForgetList.snapshot(in: folder)
    #expect(!remaining.contains("first.enc"))
    #expect(remaining.contains("late.enc"))
    #expect(try !DriveForgetList.turnOffIfEmpty(in: folder))

    try Data([0xff]).write(to: recovery)
    #expect(throws: DecodingError.self) { try DriveForgetList.snapshot(in: folder) }
    #expect(throws: DecodingError.self) { try DriveForgetList.turnOffIfEmpty(in: folder) }
    #expect(GoogleDriveSwitch.isOn(in: folder))
    #expect(try Data(contentsOf: recovery) == Data([0xff]))
}
