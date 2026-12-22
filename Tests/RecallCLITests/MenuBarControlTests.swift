import Foundation
import RecallCore
import RecallKit
import Testing

@testable import RecallCLI

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-menu-bar-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func writeStatus(in folder: URL, menuBarItemShown: Bool?) throws {
    try AppStatusFile.write(
        AppStatus(
            pid: ProcessInfo.processInfo.processIdentifier,
            version: "0.1.0",
            accessibilityTrusted: true,
            state: .recording,
            writtenAt: Date(),
            menuBarItemShown: menuBarItemShown
        ),
        in: folder
    )
}

@Test func statusSaysWhereToLookWhenTheMenuBarIconIsNotShowing() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try writeStatus(in: folder, menuBarItemShown: false)

    let lines = AppStatusLines.lines(in: folder)

    #expect(
        lines.contains(
            "  Menu bar: Recall's icon is not showing. Look behind « in the menu bar: macOS "
                + "moves icons there when the bar is full. A full-screen app also hides the "
                + "whole bar."
        )
    )
}

@Test(arguments: [true, nil] as [Bool?])
func statusSaysNothingAboutTheMenuBarWhenTheIconShowsOrIsUnknown(shown: Bool?) throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try writeStatus(in: folder, menuBarItemShown: shown)

    #expect(!AppStatusLines.lines(in: folder).contains { $0.contains("Menu bar") })
}

@Test func turningTheServerOnWhileTheAppRunsSavesTheSettingAndAsksTheApp() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let line = try AppRequests.setServer(
        enabled: true,
        dataDirectory: folder,
        now: now,
        appIsRunning: true
    )

    #expect(try ConfigFile.load(dataDirectory: folder).server.isEnabled)
    let state = RecordingControl(dataDirectory: folder).currentOrPaused()
    #expect(state.request == AppRequest(kind: .serverOn, requestedAt: now))
    #expect(line.hasPrefix("Local server turned on. Recall.app is applying it now"))
}

@Test func turningTheServerOffWithNoAppRunningOnlySavesTheSetting() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try ConfigFile.setServerEnabled(true, dataDirectory: folder)

    let line = try AppRequests.setServer(enabled: false, dataDirectory: folder, appIsRunning: false)

    #expect(try !ConfigFile.load(dataDirectory: folder).server.isEnabled)
    #expect(RecordingControl(dataDirectory: folder).currentOrPaused().request == nil)
    #expect(line.contains("Recall.app is not running; it applies the setting when it starts."))
}

@Test func theAppFoundRunningIsTheOneThatWroteAFreshStatus() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(AppRequests.runningApp(in: folder) == nil)
    try writeStatus(in: folder, menuBarItemShown: true)

    #expect(AppRequests.runningApp(in: folder)?.pid == ProcessInfo.processInfo.processIdentifier)
    #expect(AppRequests.runningApp(in: folder, now: Date().addingTimeInterval(3_600)) == nil)
}

@Test func theServerSwitchAndQuitAreCommands() {
    let top = RecallCommand.configuration.subcommands.compactMap { $0.configuration.commandName }
    let server = ServerCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(top.contains("quit"))
    #expect(server.contains("on"))
    #expect(server.contains("off"))
}

@Test func appStatusDisplaysOnlyOneValidReportedRevision() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try writeStatus(in: folder, menuBarItemShown: true)
    let file = AppStatusFile.url(in: folder)
    let original = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    )
    func header(_ updates: [String: Any]) throws -> String {
        var fields = original
        for (name, value) in updates { fields[name] = value }
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        return try #require(AppStatusLines.lines(in: folder).first)
    }
    let revision = String(repeating: "0123cafe", count: 5)
    let plain = try header([:])
    #expect(plain.contains("version 0.1.0, reported"))
    let ordinary = try header(["revision": revision])
    #expect(ordinary.contains("version 0.1.0 (0123cafe), reported"))
    #expect(!ordinary.contains(revision))
    let verification = try header(["verificationRevision": revision])
    #expect(verification.contains("version 0.1.0 (verification only, 0123cafe), reported"))
    for invalid in [
        ["revision": revision, "verificationRevision": revision],
        ["revision": revision + "\nextra"],
        ["verificationRevision": revision.uppercased()],
        ["revision": String(revision.prefix(8))],
        ["revision": 123],
        ["verificationRevision": ["data": "extra"]],
        ["revision": revision, "verificationRevision": [123]],
        ["revision": 123, "verificationRevision": revision],
        ["revision": revision, "verificationRevision": NSNull()],
    ] as [[String: Any]] {
        let line = try header(invalid)
        #expect(line.contains("version 0.1.0, reported") && !line.contains("extra"))
        let status = try #require(try AppStatusFile.read(in: folder))
        #expect(status.buildStamp == nil && status.state == .recording)
        #expect(!status.isStale(isRunning: { _ in true }))
        let outcome = try BufferDiscardRequest(dataDirectory: folder).send(
            now: status.writtenAt,
            timeout: 0,
            isRunning: { $0 == status.pid }
        )
        #expect(outcome == .noAnswer)
    }
    let injected = try header(["version": "0.1.0\nextra", "revision": revision])
    #expect(!injected.contains("extra") && !injected.contains("0123cafe"))
    let stale = try header(["writtenAt": "2001-01-01T00:00:00Z", "revision": revision])
    #expect(stale.contains("not reporting") && !stale.contains("0123cafe"))
}
