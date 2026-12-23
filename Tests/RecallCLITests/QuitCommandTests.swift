import ArgumentParser
import Foundation
import RecallCore
import Testing

@testable import RecallCLI
@testable import RecallKit

private func dataFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("quit-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

@Test func recallQuitAsksOpenConnectionsToCloseEvenWithoutTheApp() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let lease = try RecallSessions.register(.mcp, in: data)
    defer { lease.end() }

    try QuitCommand.parse(["--data-dir", data.path, "--wait", "0"]).run()

    #expect(RecallSessions.activeStop(in: data)?.reason == .quit)
    let drain = RecallSessions.waitForDrain(in: data, timeout: 0)
    #expect(drain == .remaining([lease.record]))
    #expect(SessionLines.drained(drain, before: 1) == "AI connections not closed yet: 1.")
}

@Test func recallQuitAppOnlyLeavesConnectionsOpen() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let lease = try RecallSessions.register(.mcp, in: data)
    defer { lease.end() }

    let command = try QuitCommand.parse(["--data-dir", data.path, "--app-only", "--wait", "0"])
    try command.run()

    #expect(command.appOnly)
    #expect(RecallSessions.activeStop(in: data) == nil)
    #expect(RecallSessions.live(in: data) == [lease.record])
}

@Test func quitLinesNameHowManyConnectionsClosed() throws {
    #expect(try !QuitCommand.parse([]).appOnly)
    #expect(SessionLines.drained(.drained, before: 0) == nil)
    #expect(SessionLines.drained(.drained, before: 2) == "AI connections closed: 2.")
}

@Test func recallQuitStopsWaitingWhenTheAppRefuses() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let asked = Date()
    #expect(!AppRequests.refusedToQuit(since: asked, in: data))
    var status = try writeStatus(in: data)
    #expect(!AppRequests.refusedToQuit(since: asked, in: data))
    status.quitRefusedAt = asked.addingTimeInterval(-60)
    try AppStatusFile.write(status, in: data)
    #expect(!AppRequests.refusedToQuit(since: asked, in: data))
    status.quitRefusedAt = asked.addingTimeInterval(3600)
    try AppStatusFile.write(status, in: data)
    #expect(AppRequests.refusedToQuit(since: asked, in: data))
    let started = Date()
    #expect(throws: ExitCode.failure) {
        try QuitCommand.parse(["--data-dir", data.path, "--app-only", "--wait", "180"]).run()
    }
    #expect(Date().timeIntervalSince(started) < 90)
}

private let thisCopy = "/recall-quit-test/this/Recall.app"
private let build = stamp("abcd1234")

private func stamp(_ part: String) -> AppBuildStamp? {
    AppBuildStamp(revision: String(repeating: part, count: 5), verificationRevision: nil)
}

private func writeStatus(
    in data: URL,
    pid: Int32 = ProcessInfo.processInfo.processIdentifier,
    appPath: String? = thisCopy,
    launch: UUID? = UUID(),
    stamp: AppBuildStamp? = build,
    version: String = RecallVersion.current,
    writtenAt: Date = Date()
) throws -> AppStatus {
    var status = AppStatus(
        pid: pid,
        version: version,
        accessibilityTrusted: true,
        state: .recording,
        writtenAt: writtenAt,
        appPath: appPath
    )
    status.launchID = launch
    status.buildStamp = stamp
    try AppStatusFile.write(status, in: data)
    return status
}

@Test func quitForOneAppAsksOnlyThatLaunchAndKeepsTheOtherSettings() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let status = try writeStatus(in: data)
    let control = RecordingControl(dataDirectory: data)
    try control.write(RecordingState(paused: true, callMode: true))

    #expect(
        try AppRequests.askToQuit(
            pid: status.pid,
            thisCopy: thisCopy,
            build: build,
            dataDirectory: data
        )
    )
    let state = try control.read()
    #expect(state.request?.kind == .quit)
    #expect(state.request?.launchID == status.launchID)
    #expect(state.paused && state.callMode)
}

@Test(arguments: [
    "absent", "stale", "exited", "otherPid", "otherCopy", "noCopy", "noLaunch", "otherBuild",
    "noBuild", "noControl", "otherVersion",
])
func quitForOneAppAsksNothingItCannotTieToThisCopy(scenario name: String) throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let own = ProcessInfo.processInfo.processIdentifier
    let exited = Int32.max
    switch name {
    case "absent": break
    case "stale": _ = try writeStatus(in: data, writtenAt: Date().addingTimeInterval(-600))
    case "exited": _ = try writeStatus(in: data, pid: exited)
    case "otherCopy": _ = try writeStatus(in: data, appPath: "/recall-quit-test/other/Recall.app")
    case "noLaunch": _ = try writeStatus(in: data, launch: nil)
    case "otherBuild": _ = try writeStatus(in: data, stamp: stamp("1234abcd"))
    case "otherVersion": _ = try writeStatus(in: data, version: "0.0.0")
    default: _ = try writeStatus(in: data)
    }
    let control = RecordingControl(dataDirectory: data)
    if name != "noControl" {
        try control.write(RecordingState(paused: true))
    }
    let before = try? Data(contentsOf: control.fileURL)

    let asked = try AppRequests.askToQuit(
        pid: name == "exited" ? exited : name == "otherPid" ? own + 1 : own,
        thisCopy: name == "noCopy" ? nil : thisCopy,
        build: name == "noBuild" ? nil : build,
        dataDirectory: data
    )

    #expect(!asked)
    #expect((try? Data(contentsOf: control.fileURL)) == before)
}

@Test func quitForOneAppLeavesConnectionsOpenAndCreatesNothing() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let lease = try RecallSessions.register(.mcp, in: data)
    defer { lease.end() }
    let status = try writeStatus(in: data)
    let command = try QuitCommand.parse(["--data-dir", data.path, "--app-pid", "\(status.pid)"])

    let before = try FileManager.default.contentsOfDirectory(atPath: data.path).sorted()
    #expect(throws: ExitCode.failure) { try command.run() }
    let after = try FileManager.default.contentsOfDirectory(atPath: data.path).sorted()
    #expect(after == before)
    #expect(RecallSessions.activeStop(in: data) == nil)
    #expect(RecallSessions.live(in: data) == [lease.record])
    let control = RecordingControl(dataDirectory: data).fileURL
    #expect(!FileManager.default.fileExists(atPath: control.path))
}
