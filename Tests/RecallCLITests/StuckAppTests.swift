import Foundation
import RecallKit
import Testing

@testable import RecallCLI

private func lines(appPath: String?) throws -> String {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-stuck-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let status = AppStatus(
        pid: ProcessInfo.processInfo.processIdentifier,
        version: "1.0.0",
        accessibilityTrusted: true,
        state: .recording,
        writtenAt: Date().addingTimeInterval(-600),
        appPath: appPath
    )
    try AppStatusFile.write(status, in: folder)
    return try #require(AppStatusLines.lines(in: folder).first)
}

@Test func anOpenAppThatStoppedAnsweringIsNotCalledClosed() throws {
    let own = try #require(AppStatus.executable(of: ProcessInfo.processInfo.processIdentifier))
    let folder = URL(fileURLWithPath: own).deletingLastPathComponent().path

    #expect(try lines(appPath: folder).contains("open but not answering (last seen 10 min ago)"))
    #expect(try lines(appPath: "/Applications/Recall.app").contains("not running"))
    #expect(try lines(appPath: nil).contains("not running"))
}
