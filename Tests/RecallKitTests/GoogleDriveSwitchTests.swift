import Foundation
import Testing

@testable import RecallKit

@Test func theGoogleDriveSwitchLivesInTheDataFolder() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-drive-switch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }

    #expect(!GoogleDriveSwitch.isOn(in: folder))
    try GoogleDriveSwitch.set(true, in: folder)
    #expect(GoogleDriveSwitch.isOn(in: folder))
    try GoogleDriveSwitch.set(true, in: folder)
    try GoogleDriveSwitch.set(false, in: folder)
    #expect(!GoogleDriveSwitch.isOn(in: folder))
    try GoogleDriveSwitch.set(false, in: folder)
}
