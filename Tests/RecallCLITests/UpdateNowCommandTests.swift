import ArgumentParser
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallCLI
@testable import RecallKit

extension InMemoryKeyStore: @unchecked Sendable {}

private let thisCopy = "/recall-update-now-test/this/Recall.app"
private let otherCopy = "/recall-update-now-test/other/Recall.app"
private let build = AppBuildStamp(
    revision: String(repeating: "abcd1234", count: 5),
    verificationRevision: nil
)
private let start = Date(timeIntervalSince1970: 1_800_000_000.4)

private struct Folder {
    let data: URL
    let keys = InMemoryKeyStore()

    init() throws {
        data = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(
            at: data,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let database = try RecallDatabase.open(in: data, keyStore: keys)
        for (offset, text) in ["Generated note one", "Generated note two"].enumerated() {
            try database.moments.insert(
                Moment(
                    timestamp: Date().addingTimeInterval(Double(offset * 60 - 3_600)),
                    appName: "Editor",
                    bundleID: "example.Editor",
                    windowTitle: "Generated",
                    text: text,
                    source: .accessibility
                )
            )
        }
        try RecordingControl(dataDirectory: data).write(RecordingState())
    }

    func remove() {
        try? FileManager.default.removeItem(at: data)
    }
}

private final class FakeApp {
    struct Launch {
        var version = "1.0.1"
        var appPath: String? = thisCopy
        var schema: Int? = 10
        var state: AppStatus.State?
        var libraryAfter: TimeInterval = 2
        var at: TimeInterval = 40
    }

    let folder: Folder
    var now = start
    var pid: Int32 = 4100
    var alive: Set<Int32> = [4100]
    var launch = UUID()
    var version = RecallVersion.current
    var stamp = build
    var appPath: String? = thisCopy
    var state = AppStatus.State.recording
    var schema: Int? = 10
    var libraryAt: Date?
    var report: AppUpdateReport? = AppUpdateReport(phase: .available, line: "")
    var inbox = UpdateNowInbox(alreadyThere: nil)
    var respondsAfter: TimeInterval = 0
    var plan: [AppUpdateReport] = []
    var session: UUID?
    var answered: Date?
    var requests: [UpdateNowRequest] = []
    var comesBack: Launch? = Launch()
    var events: [Int: (FakeApp) -> Void] = [:]
    var ticks = 0
    var historyBroken = false
    var historyEmpty = false

    init(_ folder: Folder) {
        self.folder = folder
    }

    var control: RecordingControl { RecordingControl(dataDirectory: folder.data) }

    func write() throws {
        let opened = libraryAt.map { now >= $0 } ?? true
        var status = AppStatus(
            pid: pid,
            version: version,
            accessibilityTrusted: true,
            state: opened ? state : .starting,
            writtenAt: now,
            appPath: appPath
        )
        status.launchID = launch
        status.buildStamp = stamp
        status.appUpdate = report
        status.databaseSchema = opened ? schema : nil
        try AppStatusFile.write(status, in: folder.data)
    }

    func send(_ action: UpdateNowRequest.Action) {
        let asked = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down) + 5)
        _ = try? control.update {
            $0.updateNow = UpdateNowRequest(action: action, requestedAt: asked, launchID: launch)
        }
    }

    func tick(_ seconds: TimeInterval) {
        now += seconds
        ticks += 1
        events.removeValue(forKey: ticks)?(self)
        guard alive.contains(pid) else {
            relaunch()
            return
        }
        if report?.phase == .restarting, plan.isEmpty {
            alive.remove(pid)
            return
        }
        let waiting = (try? control.read())?.updateNow
        if let waiting,
            respondsAfter == 0 || now.timeIntervalSince(waiting.requestedAt) >= respondsAfter,
            let request = inbox.take(waiting, now: now, launch: launch)
        {
            requests.append(request)
            answered = request.requestedAt
            switch request.action {
            case .cancel:
                if report?.isRunning == true {
                    report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
                }
                plan = []
            case .install:
                if report?.isRunning != true {
                    session = UUID()
                    if !plan.isEmpty { report = plan.removeFirst() }
                }
            }
        } else if session != nil, report?.isRunning == true, !plan.isEmpty {
            report = plan.removeFirst()
        }
        report?.answered = answered
        report?.session = session
        try? write()
    }

    private func relaunch() {
        guard let next = comesBack, now.timeIntervalSince(start) >= next.at else { return }
        pid += 1
        alive.insert(pid)
        launch = UUID()
        inbox = UpdateNowInbox(alreadyThere: (try? control.read())?.updateNow)
        version = next.version
        appPath = next.appPath
        schema = next.schema
        libraryAt = now.addingTimeInterval(next.libraryAfter)
        let paused = (try? control.read().paused) == true
        state = next.state ?? (paused ? .paused : .recording)
        report = AppUpdateReport(phase: .available, line: "")
        session = nil
        answered = nil
        try? write()
    }

    func flow() -> UpdateNowFlow {
        var flow = UpdateNowFlow(directory: folder.data, thisCopy: thisCopy, build: build)
        flow.clock = { self.now }
        flow.pause = { self.tick($0) }
        flow.isRunning = { self.alive.contains($0) }
        let data = folder.data
        let keys = folder.keys
        flow.readHistory = {
            if self.historyBroken { return nil }
            if self.historyEmpty { return 0 }
            return UpdateNowFlow.history(in: data, keyStore: keys)
        }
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
private let installing = [checking, downloading, downloading, restarting]

@Test(arguments: [
    "absent", "stale", "otherCopy", "otherBuild", "otherVersion", "noPath", "oldBuild",
    "unavailable", "noControl",
])
func updateNowRefusesWhatItCannotTieToThisSignedCopy(scenario name: String) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    switch name {
    case "otherCopy": app.appPath = otherCopy
    case "otherBuild":
        app.stamp = AppBuildStamp(
            revision: String(repeating: "1", count: 40),
            verificationRevision: nil
        )
    case "otherVersion": app.version = "0.9.0"
    case "noPath": app.appPath = nil
    case "oldBuild": app.report = nil
    case "unavailable":
        app.report = AppUpdateReport(
            phase: .unavailable,
            line: "This build of Recall does not include signed updates."
        )
    default: break
    }
    if name != "absent" { try app.write() }
    if name == "stale" { app.now += 600 }
    if name == "noControl" { try FileManager.default.removeItem(at: app.control.fileURL) }
    let before = try? Data(contentsOf: app.control.fileURL)

    let (outcome, _) = try run(app)

    #expect(!outcome.succeeded)
    #expect((try? Data(contentsOf: app.control.fileURL)) == before)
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

@Test func aVerifiedUpdateNeedsTheSameCopyANewerVersionTheLibraryAndHistory() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    let until = start.addingTimeInterval(3_600)
    try app.control.write(RecordingState(paused: true, pausedUntil: until))
    app.state = .paused
    try app.write()
    app.plan = installing

    let (outcome, said) = try run(app)

    #expect(outcome.succeeded)
    #expect(
        outcome.line
            == "Recall 1.0.1 is running from the same copy, its library opened and history is readable. Recording stays paused, as before. "
            + UpdateNowFlow.connections
    )
    #expect(said.prefix(3) == [checking.line, downloading.line, restarting.line])
    #expect(app.requests.map(\.action) == [.install])
    #expect(UpdateNowFlow.history(in: folder.data, keyStore: folder.keys) == 1)
    let control = try app.control.read()
    #expect(control.paused)
    #expect(control.pausedUntil == until)
    #expect(control.request == nil)
}

@Test(arguments: [
    "otherCopy", "sameBuild", "older", "notTarget", "schema", "library", "error", "lostPause",
    "pausedDuringWait", "history", "emptyHistory", "quitEarly", "never",
])
func aRestartThatIsNotTheRequestedUpdateIsNeverASuccess(scenario name: String) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = installing
    var next = FakeApp.Launch()
    switch name {
    case "otherCopy": next.appPath = otherCopy
    case "sameBuild": next.version = RecallVersion.current
    case "older":
        next.version = "0.9.9"
        app.plan = [checking, AppUpdateReport(phase: .restarting, line: "Recall restarts soon.")]
    case "notTarget": next.version = "1.0.2"
    case "schema": next.schema = 11
    case "library": next.libraryAfter = 10_000
    case "error": next.state = .error
    case "lostPause":
        try app.control.write(RecordingState(paused: true))
        app.state = .paused
        try app.write()
        next.state = .recording
    case "pausedDuringWait":
        app.events[5] = { app in
            _ = try? app.control.update { $0.paused = true }
            app.state = .paused
        }
        next.state = .recording
    case "history": app.events[6] = { $0.historyBroken = true }
    case "emptyHistory": app.events[6] = { $0.historyEmpty = true }
    case "quitEarly":
        app.plan = [checking, downloading]
        app.events[4] = { $0.alive.remove($0.pid) }
    case "never": app.comesBack = nil
    default: break
    }
    if name != "never" { app.comesBack = next }

    let (outcome, _) = try run(app)

    #expect(!outcome.succeeded)
    let fragment: String =
        switch name {
        case "otherCopy": "A different copy of Recall started"
        case "sameBuild": "it is still version"
        case "older": "which isn’t newer than"
        case "notTarget": "instead of 1.0.1"
        case "schema": "from schema 10 to 11"
        case "library": "hasn’t confirmed that it opened its library"
        case "error": "reports a problem"
        case "lostPause", "pausedDuringWait": "Recording was paused before the update"
        case "history": "couldn’t read the history"
        case "emptyHistory": "its history looks empty"
        case "quitEarly": UpdateNowFlow.quitEarly
        default: UpdateNowFlow.notBack
        }
    #expect(outcome.line.contains(fragment))
    #expect(!outcome.line.contains("rolled back"))
}

@Test func finalAnswersAreReportedHonestly() throws {
    let cases: [(AppUpdateReport, Bool)] = [
        (AppUpdateReport(phase: .upToDate, line: "Recall is up to date."), true),
        (AppUpdateReport(phase: .stopped, line: "Recall needs about 616 MB free."), false),
        (AppUpdateReport(phase: .attention, line: "Recall 2.0 needs your review."), false),
        (AppUpdateReport(phase: .unavailable, line: "This copy isn’t signed."), false),
    ]
    for (final, succeeded) in cases {
        let folder = try Folder()
        defer { folder.remove() }
        let app = FakeApp(folder)
        try app.write()
        app.plan = [checking, final]

        let (outcome, said) = try run(app)

        #expect(outcome == UpdateNowFlow.Outcome(succeeded: succeeded, line: final.line))
        #expect(said.last == final.line)
    }
}

@Test func aLateAnswerIsWithdrawnAndNeverStartsAnUpdate() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = installing
    app.respondsAfter = UpdateNowRequest.lifetime + 3
    #expect(UpdateNowFlow.answerLimit > UpdateNowRequest.lifetime)

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowFlow.Outcome(succeeded: false, line: UpdateNowFlow.noAnswer))
    #expect(try app.control.read().updateNow == nil)
    for _ in 0..<200 { app.tick(0.5) }
    #expect(app.requests.isEmpty)
    #expect(app.session == nil)
    #expect(app.alive.contains(app.pid))

    let slow = FakeApp(folder)
    try slow.write()
    slow.plan = [checking, AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")]
    slow.respondsAfter = UpdateNowRequest.lifetime - 3
    #expect(try run(slow).0.succeeded)
}

@Test func anotherCancelEndsTheFirstWaiterWithoutStrandingIt() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, downloading, downloading, downloading, downloading, restarting]
    app.events[4] = { $0.send(.cancel) }

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowFlow.Outcome(succeeded: false, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.install, .cancel])
    #expect(app.alive.contains(app.pid))
}

@Test func aSecondRequestJoinsAndANewSessionIsNeverMistakenForThisOne() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let joined = FakeApp(folder)
    try joined.write()
    joined.plan = installing
    joined.events[3] = { $0.send(.install) }
    let (together, _) = try run(joined)
    #expect(together.succeeded)
    #expect(joined.requests.map(\.action) == [.install, .install])

    let other = try Folder()
    defer { other.remove() }
    let replaced = FakeApp(other)
    try replaced.write()
    replaced.plan = [checking, downloading, downloading, downloading, restarting]
    replaced.events[3] = { app in
        app.report = AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")
        app.session = UUID()
        app.report = AppUpdateReport(phase: .checking, line: "Checking for updates…")
    }
    let (outcome, _) = try run(replaced)
    #expect(outcome == UpdateNowFlow.Outcome(succeeded: false, line: UpdateNowFlow.replaced))
}

@Test func aTimeoutLeavesAVisibleUpdateTheUserCanStop() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    let held = AppUpdateReport(
        phase: .waiting,
        line: "Recall 1.0.1 is ready to install. Waiting for call mode to end.",
        version: "1.0.1"
    )
    app.plan = [held]

    let (outcome, _) = try run(app, wait: 5)

    #expect(!outcome.succeeded)
    #expect(outcome.line.hasPrefix("Still updating: " + held.line))
    #expect(outcome.line.contains("10-second notice"))
    #expect(outcome.line.contains("recall update-now --cancel"))
    #expect(app.alive.contains(app.pid))
}

@Test func cancelSaysExactlyWhatHappened() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.control.write(RecordingState(paused: true))
    try app.write()
    app.plan = [checking, downloading]
    _ = try run(app, wait: 1)

    let (canceled, _) = try run(app, .cancel)
    #expect(canceled == UpdateNowFlow.Outcome(succeeded: true, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.install, .cancel])
    let times = app.requests.map(\.requestedAt)
    #expect(times[1] > times[0])
    #expect(times.allSatisfy { $0.timeIntervalSince1970 == $0.timeIntervalSince1970.rounded() })
    #expect(try app.control.read().paused)

    let (again, _) = try run(app, .cancel)
    #expect(again == UpdateNowFlow.Outcome(succeeded: true, line: "No update was in progress."))
}

@Test func versionsCompareByNumberNotText() {
    #expect(UpdateNowFlow.isNewer("1.0.10", than: "1.0.9"))
    #expect(UpdateNowFlow.isNewer("1.1", than: "1.0.9"))
    #expect(!UpdateNowFlow.isNewer("1.0.0", than: "1.0.0"))
    #expect(!UpdateNowFlow.isNewer("1.0.0", than: "1.0.0-rc.4"))
    #expect(!UpdateNowFlow.isNewer("0.9.9", than: "1.0.0"))
}

@Test func theCommandIsListedWithItsRequestRule() throws {
    let help = UpdateNowCommand.helpMessage(columns: 400)
    #expect(help.contains("only when the person using this Mac asks for it"))
    #expect(try UpdateNowCommand.parse(["--cancel"]).cancel)
    #expect(try UpdateNowCommand.parse([]).wait == 600)
}
