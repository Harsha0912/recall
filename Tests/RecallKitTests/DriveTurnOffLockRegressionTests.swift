import Foundation
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

@Test func turningDriveOffAndQueueingADeletionNeedTheSameLock() throws {
    let folder = temporaryFolder("recall-drive-off-lock")
    defer { try? FileManager.default.removeItem(at: folder) }
    let lock = folder.appendingPathComponent(ProcessLock.driveForget.fileName)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    try GoogleDriveSwitch.set(true, in: folder)

    #expect(throws: StorageError.self) { try DriveForgetList.turnOffIfEmpty(in: folder) }
    #expect(GoogleDriveSwitch.isOn(in: folder))
    #expect(throws: StorageError.self) {
        try DriveForgetList.addIfEnabled(["made-up.enc"], in: folder)
    }
    #expect(try DriveForgetList.loadPending(in: folder).isEmpty)

    try Data("old.enc\n".utf8).write(to: folder.appendingPathComponent(DriveForgetList.fileName))
    #expect(throws: StorageError.self) { try DriveForgetList.turnOffIfEmpty(in: folder) }
}
