import Foundation
import OSLog
import RecallKit
import Testing

@testable import RecallApp

@MainActor
@Test(arguments: [true, false])
func theWelcomeWindowAndTheStatusFileBothNoticeANewPermission(fromWindow: Bool) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-permission-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var report = PermissionReport(
        accessibility: .granted,
        screenRecording: .granted,
        microphone: .denied
    )
    let watch = PermissionWatch(read: { report })
    var granted: [Set<Permission>] = []
    watch.onGranted = { granted.append($0) }
    let window = OnboardingWindow(dataDirectory: folder)
    window.readPermissions = { watch.current() }
    let model = window.makeModel(returning: false, moved: false)
    let writer = AppStatusWriter(
        dataDirectory: folder,
        logger: Logger(subsystem: "recall-tests", category: "permission"),
        readPermissions: { watch.current() },
        readLoginItem: { .disabled }
    )
    writer.write(MenuState())
    #expect(granted.isEmpty)

    report.microphone = .granted
    if fromWindow { model.refresh() } else { writer.write(MenuState()) }
    #expect(granted == [[.microphone]])
    model.refresh()
    writer.write(MenuState())
    #expect(granted == [[.microphone]])
}
