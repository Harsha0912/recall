import ArgumentParser
import Foundation
import RecallCore
import Testing

@testable import RecallCLI
@testable import RecallKit

private let thisCopy = "/recall-update-now-test/this/Recall.app"
private let build = AppBuildStamp(
    revision: String(repeating: "abcd1234", count: 5),
    verificationRevision: nil
)

private func dataFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-now-" + UUID().uuidString.prefix(8), isDirectory: true)
    try FileManager.default.createDirectory(
        at: url,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return url
}

private final class FakeApp {
    enum Return {
        case newVersion(String)
        case sameVersion
        case never
    }

    let data: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000.4)
    var pid: Int32 = 4100
    var alive: Set<Int32> = [4100]
    var launch = UUID()
    var version = RecallVersion.current
    var stamp = build
    var appPath: String? = thisCopy
    var paused = true
    var report: AppUpdateReport? = AppUpdateReport(phase: .available, line: "")
    var answers = true
    var plan: [AppUpdateReport] = []
    var comesBack = Return.newVersion("1.0.1")
    var answered: Date?
    var requests: [UpdateNowRequest] = []

    init(data: URL) {
        self.data = data
    }

    func write() throws {
        var status = AppStatus(
            pid: pid,
            version: version,
            accessibilityTrusted: true,
            state: paused ? .paused : .recording,
            writtenAt: now,
            appPath: appPath
        )
        status.launchID = launch
        status.buildStamp = stamp
        status.appUpdate = report
        status.databaseSchema = 10
        try AppStatusFile.write(status, in: data)
    }

    func tick(_ seconds: TimeInterval) {
        now += seconds
        guard alive.contains(pid) else {
            relaunch()
            return
        }
        if report?.phase == .restarting, plan.isEmpty, answered != nil {
            alive.remove(pid)
            return
        }
        let request = (try? RecordingControl(dataDirectory: data).read())?.updateNow
        if answers, let request, request.launchID == launch, request.requestedAt != answered {
            requests.append(request)
            answered = request.requestedAt
            if request.action == .cancel {
                plan = []
                if report?.isRunning == true {
                    report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
                }
            } else if !plan.isEmpty {
                report = plan.removeFirst()
            }
        } else if answered != nil, !plan.isEmpty {
            report = plan.removeFirst()
        }
        report?.answered = answered
        try? write()
    }

    private func relaunch() {
        switch comesBack {
        case .never: return
        case .sameVersion: break
        case .newVersion(let next): version = next
        }
        guard now.timeIntervalSince1970 > 1_800_000_030 else { return }
        pid += 1
        alive.insert(pid)
        launch = UUID()
        report = AppUpdateReport(phase: .available, line: "")
        try? write()
    }

    func flow() -> UpdateNowFlow {
        var flow = UpdateNowFlow(directory: data, thisCopy: thisCopy, build: build)
        flow.clock = { self.now }
        flow.pause = { self.tick($0) }
        flow.isRunning = { self.alive.contains($0) }
        return flow
    }
}

private func run(
    _ app: FakeApp,
    _ action: UpdateNowRequest.Action = .install,
    wait: TimeInterval = 600
) throws -> (UpdateNowFlow.Outcome, [String]) {
    var said: [String] = []
    let outcome = try app.flow().run(action, wait: wait) { said.append($0) }
    return (outcome, said)
}

private let checking = AppUpdateReport(phase: .checking, line: "Checking for updates…")
private let downloading = AppUpdateReport(
    phase: .downloading,
    line: "Downloading Recall 1.0.1…",
    version: "1.0.1"
)
private let restarting = AppUpdateReport(
    phase: .restarting,
    line: "Recall restarts in a few seconds to install 1.0.1. Your other apps stay open.",
    version: "1.0.1"
)

@Test(arguments: [
    "absent", "stale", "otherCopy", "otherBuild", "otherVersion", "noLaunch", "oldBuild",
    "unavailable", "noControl",
])
func updateNowRefusesWhatItCannotTieToThisSignedCopy(scenario name: String) throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let app = FakeApp(data: data)
    switch name {
    case "otherCopy": app.appPath = "/recall-update-now-test/other/Recall.app"
    case "otherBuild":
        app.stamp = AppBuildStamp(revision: String(repeating: "1", count: 40), verificationRevision: nil)
    case "otherVersion": app.version = "0.9.0"
    case "noLaunch": app.appPath = nil
    case "oldBuild": app.report = nil
    case "unavailable":
        app.report = AppUpdateReport(
            phase: .unavailable,
            line: "This build of Recall does not include signed updates. To update this copy, install the next release by hand once."
        )
    default: break
    }
    if name != "absent" { try app.write() }
    if name == "stale" { app.now += 600 }
    let control = RecordingControl(dataDirectory: data)
    if name != "noControl" { try control.write(RecordingState(paused: true)) }
    let before = try? Data(contentsOf: control.fileURL)

    let (outcome, _) = try run(app)

    #expect(!outcome.succeeded)
    #expect((try? Data(contentsOf: control.fileURL)) == before)
    let expected: String =
        switch name {
        case "absent", "stale": UpdateNowFlow.notRunning
        case "oldBuild": UpdateNowFlow.oldBuild
        case "unavailable": app.report?.line ?? ""
        case "noControl": UpdateNowFlow.noControl
        default: UpdateNowFlow.otherCopy
        }
    #expect(outcome.line == expected)
    #expect(app.requests.isEmpty)
}

@Test func updateNowInstallsRestartsAndChecksTheNewCopy() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let app = FakeApp(data: data)
    try app.write()
    let until = app.now.addingTimeInterval(3_600)
    try RecordingControl(dataDirectory: data).write(RecordingState(paused: true, pausedUntil: until))
    app.plan = [checking, downloading, downloading, restarting]

    let (outcome, said) = try run(app)

    #expect(outcome.succeeded)
    #expect(
        outcome.line
            == "Recall 1.0.1 is running. Recording stays paused, as before. "
            + UpdateNowFlow.connections
    )
    #expect(said.prefix(3) == [checking.line, downloading.line, restarting.line])
    #expect(app.requests.map(\.action) == [.install])
    #expect(app.requests.first?.requestedAt.timeIntervalSince1970.rounded(.down) == 1_800_000_000)
    let control = try RecordingControl(dataDirectory: data).read()
    #expect(control.paused)
    #expect(control.pausedUntil == until)
    #expect(control.request == nil)
}

@Test func updateNowSaysWhenRecallDoesNotComeBackOrDidNotChange() throws {
    for comesBack in [FakeApp.Return.never, .sameVersion] {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let app = FakeApp(data: data)
        app.comesBack = comesBack
        try app.write()
        try RecordingControl(dataDirectory: data).write(RecordingState())
        app.plan = [checking, restarting]

        let (outcome, _) = try run(app)

        #expect(!outcome.succeeded)
        if case .never = comesBack {
            #expect(outcome.line == UpdateNowFlow.notBack)
        } else {
            #expect(outcome.line.hasPrefix("Recall restarted, but it is still version"))
        }
    }
}

@Test func updateNowReportsFinalAnswersHonestly() throws {
    let cases: [(AppUpdateReport, Bool)] = [
        (AppUpdateReport(phase: .upToDate, line: "Recall is up to date."), true),
        (
            AppUpdateReport(
                phase: .stopped,
                line: "Recall needs about 616 MB free to install 1.0.1. Free up space, then try again."
            ), false
        ),
        (
            AppUpdateReport(
                phase: .attention,
                line: "Recall 2.0 needs your review before it installs."
            ), false
        ),
        (
            AppUpdateReport(
                phase: .unavailable,
                line: "This copy of Recall isn’t signed for updates."
            ), false
        ),
    ]
    for (final, succeeded) in cases {
        let data = try dataFolder()
        defer { try? FileManager.default.removeItem(at: data) }
        let app = FakeApp(data: data)
        try app.write()
        try RecordingControl(dataDirectory: data).write(RecordingState())
        app.plan = [checking, final]

        let (outcome, said) = try run(app)

        #expect(outcome.succeeded == succeeded)
        #expect(outcome.line == final.line)
        #expect(said.last == final.line)
    }
}

@Test func updateNowWithoutAnAnswerOrPastItsWaitSaysSo() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let silent = FakeApp(data: data)
    silent.answers = false
    try silent.write()
    try RecordingControl(dataDirectory: data).write(RecordingState())
    #expect(try run(silent).0 == UpdateNowFlow.Outcome(succeeded: false, line: UpdateNowFlow.noAnswer))

    let waiting = FakeApp(data: data)
    try waiting.write()
    let held = AppUpdateReport(
        phase: .waiting,
        line: "Recall 1.0.1 is ready to install. Waiting for call mode to end.",
        version: "1.0.1"
    )
    waiting.plan = [held]
    let (outcome, _) = try run(waiting, wait: 5)
    #expect(!outcome.succeeded)
    #expect(outcome.line.hasPrefix("Still updating: " + held.line))
    #expect(waiting.alive.contains(waiting.pid))
}

@Test func cancelStopsARunningUpdateAndSaysWhenNothingRuns() throws {
    let data = try dataFolder()
    defer { try? FileManager.default.removeItem(at: data) }
    let app = FakeApp(data: data)
    try app.write()
    try RecordingControl(dataDirectory: data).write(RecordingState(paused: true))
    app.plan = [checking, downloading]
    _ = try run(app, wait: 1)

    let (canceled, _) = try run(app, .cancel)
    #expect(canceled == UpdateNowFlow.Outcome(succeeded: true, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.install, .cancel])
    let times = app.requests.map(\.requestedAt)
    #expect(times[1] > times[0])
    #expect(times.allSatisfy { $0.timeIntervalSince1970 == $0.timeIntervalSince1970.rounded() })
    #expect(try RecordingControl(dataDirectory: data).read().paused)

    let idle = FakeApp(data: data)
    try idle.write()
    let (nothing, _) = try run(idle, .cancel)
    #expect(nothing == UpdateNowFlow.Outcome(succeeded: true, line: "No update was in progress."))
}

@Test func theCommandIsListedWithItsRequestRule() throws {
    let help = UpdateNowCommand.helpMessage(columns: 400)
    #expect(help.contains("only when the person using this Mac asks for it"))
    #expect(try UpdateNowCommand.parse(["--cancel"]).cancel)
    #expect(try UpdateNowCommand.parse([]).wait == 600)
}
