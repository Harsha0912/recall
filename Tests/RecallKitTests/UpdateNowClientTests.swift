import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let thisCopy = "/recall-update-now-test/this/Recall.app"
private let otherCopy = "/recall-update-now-test/other/Recall.app"
private let build = AppBuildStamp(
    revision: String(repeating: "abcd1234", count: 5),
    verificationRevision: nil
)
private let nextBuild = AppBuildStamp(
    revision: String(repeating: "2468ace0", count: 5),
    verificationRevision: nil
)
private let start = Date(timeIntervalSince1970: 1_800_000_000.4)

private struct Folder {
    let data: URL

    init() throws {
        data = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-now-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(
            at: data,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try RecordingControl(dataDirectory: data).write(RecordingState())
    }

    func remove() {
        try? FileManager.default.removeItem(at: data)
    }
}

private final class FakeApp {
    struct Launch {
        var version = "1.0.1"
        var stamp: AppBuildStamp? = nextBuild
        var appPath: String? = thisCopy
        var schema: Int? = 10
        var earliest: Date? = start.addingTimeInterval(-7_200)
        var historyReadable = true
        var signed: Bool? = true
        var answersChecks = true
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
    var stamp: AppBuildStamp? = build
    var appPath: String? = thisCopy
    var state = AppStatus.State.recording
    var schema: Int? = 10
    var earliest: Date? = start.addingTimeInterval(-7_200)
    var historyReadable = true
    var signed: Bool? = true
    var answersChecks = true
    var libraryAt: Date?
    var report: AppUpdateReport? = AppUpdateReport(phase: .available, line: "")
    var readiness: AppUpdateReport.Readiness?
    var inbox = UpdateNowInbox(alreadyThere: nil)
    var respondsAfter: TimeInterval = 0
    var plan: [AppUpdateReport] = []
    var session: UUID?
    var answers: [Date] = []
    var requests: [UpdateNowRequest] = []
    var launches: [[UpdateNowRequest.Action]] = [[]]
    var comesBack: Launch? = Launch()
    var events: [Int: (FakeApp) -> Void] = [:]
    var alsoAnswer: UpdateNowRequest.Action?
    var duringCheck: [Int: (FakeApp) -> Void] = [:]
    var afterCheck: [Int: (FakeApp) -> Void] = [:]
    var checked = false
    var ticks = 0

    init(_ folder: Folder) {
        self.folder = folder
    }

    var control: RecordingControl { RecordingControl(dataDirectory: folder.data) }

    var opened: Bool { libraryAt.map { now >= $0 } ?? true }

    func write() throws {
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
        report?.answered = answers.last
        report?.answers = answers.isEmpty ? nil : answers
        report?.session = session
        report?.readiness = readiness
        status.appUpdate = report
        try AppStatusFile.write(status, in: folder.data)
    }

    func send(_ action: UpdateNowRequest.Action, after seconds: TimeInterval = 5) {
        let asked = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down) + seconds)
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
        checked = false
        if let waiting,
            respondsAfter == 0 || now.timeIntervalSince(waiting.requestedAt) >= respondsAfter,
            let request = inbox.take(waiting, now: now, launch: launch)
        {
            handle(request)
            if let extra = alsoAnswer {
                alsoAnswer = nil
                handle(
                    UpdateNowRequest(
                        action: extra,
                        requestedAt: request.requestedAt + 0.5,
                        launchID: launch
                    )
                )
            }
        } else if session != nil, report?.isRunning == true, !plan.isEmpty {
            report = plan.removeFirst()
        }
        try? write()
        if checked { afterCheck.removeValue(forKey: launches.count - 1)?(self) }
    }

    private func handle(_ request: UpdateNowRequest) {
        requests.append(request)
        launches[launches.count - 1].append(request.action)
        switch request.action {
        case .check:
            guard answersChecks else { return }
            let cutoff = request.historyBefore ?? request.requestedAt
            let readable = opened && historyReadable
            readiness = AppUpdateReport.Readiness(
                request: request.requestedAt,
                signed: signed,
                schema: opened ? schema : nil,
                history: readable ? earliest.map { $0 < cutoff } ?? false : nil,
                historyBefore: cutoff
            )
            checked = true
            duringCheck.removeValue(forKey: launches.count - 1)?(self)
        case .cancel:
            if report?.isRunning == true, report?.cancelable != false {
                report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
                plan = []
            }
        case .install:
            if report?.isRunning != true {
                session = UUID()
                if !plan.isEmpty { report = plan.removeFirst() }
            }
        }
        answers.append(request.requestedAt)
    }

    private func relaunch() {
        guard let next = comesBack, now.timeIntervalSince(start) >= next.at else { return }
        pid += 1
        alive.insert(pid)
        launch = UUID()
        launches.append([])
        inbox = UpdateNowInbox(alreadyThere: (try? control.read())?.updateNow)
        version = next.version
        stamp = next.stamp
        appPath = next.appPath
        schema = next.schema
        earliest = next.earliest
        historyReadable = next.historyReadable
        signed = next.signed
        answersChecks = next.answersChecks
        libraryAt = now.addingTimeInterval(next.libraryAfter)
        let paused = (try? control.read().paused) == true
        state = next.state ?? (paused ? .paused : .recording)
        report = AppUpdateReport(phase: .available, line: "")
        readiness = nil
        session = nil
        answers = []
        try? write()
    }

    func client() -> UpdateNowClient {
        var client = UpdateNowClient(directory: folder.data, thisCopy: thisCopy, build: build)
        client.clock = { self.now }
        client.pause = { self.tick($0) }
        client.isRunning = { self.alive.contains($0) }
        return client
    }
}

private func run(
    _ app: FakeApp,
    _ action: UpdateNowRequest.Action = .install,
    wait: TimeInterval = 600
) throws -> (UpdateNowClient.Outcome, [String]) {
    var said: [String] = []
    let outcome = try app.client().run(action, wait: wait) { said.append($0) }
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
    case "otherBuild": app.stamp = nextBuild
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
        case "absent", "stale": UpdateNowClient.notRunning
        case "oldBuild": UpdateNowClient.oldBuild
        case "unavailable": app.report?.line ?? ""
        case "noControl": UpdateNowClient.noControl
        default: UpdateNowClient.otherCopy
        }
    #expect(outcome.line == expected)
    #expect(app.requests.isEmpty)
}

@Test(arguments: ["unsigned", "unknownSigning", "libraryClosed", "noHistoryAnswer", "silent"])
func noInstallIsRequestedWithoutACompleteReadinessCheck(scenario name: String) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.plan = installing
    switch name {
    case "unsigned": app.signed = false
    case "unknownSigning": app.signed = nil
    case "libraryClosed": app.libraryAt = start.addingTimeInterval(10_000)
    case "noHistoryAnswer": app.historyReadable = false
    default: app.answersChecks = false
    }
    try app.write()

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unready))
    #expect(app.requests.map(\.action) == [.check])
    #expect(app.session == nil)
    #expect(try app.control.read().updateNow?.action != .install)
    #expect(app.alive.contains(app.pid))
}

@Test func anEmptyLibraryIsReadyAndMustStayReadableAfterwards() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.earliest = nil
    try app.write()
    app.plan = installing
    var next = FakeApp.Launch()
    next.earliest = start.addingTimeInterval(45)
    app.comesBack = next

    let (outcome, _) = try run(app)

    #expect(outcome.succeeded)
    #expect(outcome.line.contains("Its library reopened on schema 10."))
    #expect(!outcome.line.contains("still has history"))
}

@Test(arguments: ["pausedBefore", "pausedWhileWaiting", "recording"])
func aVerifiedUpdateIsTheSameCopyTheTargetBuildTheLibraryAndTheSameState(
    scenario name: String
) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    let until = start.addingTimeInterval(3_600)
    switch name {
    case "pausedBefore":
        try app.control.write(RecordingState(paused: true, pausedUntil: until))
        app.state = .paused
    case "pausedWhileWaiting":
        app.events[4] = { app in
            _ = try? app.control.update { $0.paused = true }
            app.state = .paused
        }
    default: break
    }
    try app.write()
    app.plan = installing

    let (outcome, said) = try run(app)

    #expect(outcome.succeeded)
    var expected =
        "Recall 1.0.1 is running from the same copy. Its library reopened on schema 10 and still holds history recorded before the update."
    if name != "recording" { expected += " Recording stays paused, as before." }
    #expect(outcome.line == expected + " " + UpdateNowClient.reconnect)
    #expect(!outcome.line.contains("approval"))
    #expect(said.prefix(3) == [checking.line, downloading.line, restarting.line])
    #expect(app.launches == [[.check, .install], [.check]])
    let control = try app.control.read()
    #expect(control.paused == (name != "recording"))
    if name == "pausedBefore" { #expect(control.pausedUntil == until) }
    #expect(control.request == nil)
}

@Test func aReleaseOfTheSameVersionCoreIsAcceptedWhenItIsTheTarget() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.version = "1.0.0-rc.4"
    try app.write()
    let target = AppUpdateReport(phase: .downloading, line: "Downloading…", version: "1.0.0")
    let restart = AppUpdateReport(phase: .restarting, line: "Restarting…", version: "1.0.0")
    app.plan = [checking, target, restart]
    var next = FakeApp.Launch()
    next.version = "1.0.0"
    app.comesBack = next
    var client = app.client()
    client.version = "1.0.0-rc.4"

    let outcome = try client.run(.install, wait: 600) { _ in }

    #expect(outcome.succeeded)
    #expect(outcome.line.hasPrefix("Recall 1.0.0 is running from the same copy."))
}

@Test(arguments: [
    "otherCopy", "sameBuild", "verificationBuild", "noStamp", "noTarget", "notTarget", "schema",
    "library", "silentAfter", "error", "lostPause", "pausedAfter", "needsPermission",
    "stoppedRecording", "history", "freshLibrary", "unreadableAfter", "unsignedAfter", "quitEarly",
    "never",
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
    case "sameBuild": next.stamp = build
    case "verificationBuild":
        next.stamp = AppBuildStamp(
            revision: nil,
            verificationRevision: String(repeating: "9", count: 40)
        )
    case "noStamp": next.stamp = nil
    case "noTarget":
        app.plan = [checking, AppUpdateReport(phase: .restarting, line: "Recall restarts soon.")]
    case "notTarget": next.version = "1.0.2"
    case "schema": next.schema = 11
    case "library": next.libraryAfter = 10_000
    case "silentAfter": next.answersChecks = false
    case "error": next.state = .error
    case "lostPause":
        try app.control.write(RecordingState(paused: true))
        app.state = .paused
        try app.write()
        next.state = .recording
    case "pausedAfter": next.state = .paused
    case "needsPermission": next.state = .needsPermission
    case "stoppedRecording": next.state = .starting
    case "history": next.earliest = nil
    case "freshLibrary": next.earliest = start.addingTimeInterval(41)
    case "unreadableAfter": next.historyReadable = false
    case "unsignedAfter": next.signed = false
    case "quitEarly":
        app.plan = [checking, downloading]
        app.events[6] = { $0.alive.remove($0.pid) }
    case "never": app.comesBack = nil
    default: break
    }
    if name != "never" { app.comesBack = next }

    let (outcome, _) = try run(app)

    #expect(!outcome.succeeded)
    let fragment: String =
        switch name {
        case "otherCopy": "A different copy of Recall started"
        case "sameBuild", "verificationBuild", "noStamp": "its release build didn’t change"
        case "noTarget": UpdateNowClient.noTarget
        case "notTarget": "instead of 1.0.1"
        case "schema": "from schema 10 to 11"
        case "library", "silentAfter", "stoppedRecording", "unreadableAfter":
            UpdateNowClient.unconfirmed
        case "error": "reports a problem"
        case "lostPause": "Recording was paused before the update"
        case "pausedAfter": "is paused now"
        case "needsPermission": "now needs permission again"
        case "history", "freshLibrary": "no longer shows history recorded before the update"
        case "unsignedAfter": "didn’t pass the signature check"
        case "quitEarly": UpdateNowClient.quitEarly
        default: UpdateNowClient.notBack
        }
    #expect(outcome.line.contains(fragment))
    #expect(!outcome.line.contains("rolled back"))
    #expect(!outcome.line.contains(UpdateNowClient.reconnect))
}

@Test(arguments: [
    "needsPermission", "resumed", "paused", "quit", "otherCopy", "otherBuild", "otherVersion",
    "error",
])
func theLatestLiveLaunchDecidesAfterTheProof(scenario name: String) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    if name == "resumed" {
        try app.control.write(RecordingState(paused: true))
        app.state = .paused
    }
    try app.write()
    app.plan = installing
    let change: (FakeApp) -> Void =
        switch name {
        case "needsPermission": { $0.state = .needsPermission }
        case "resumed":
            { app in
                _ = try? app.control.update { $0.paused = false }
                app.state = .recording
            }
        case "paused": { $0.state = .paused }
        case "otherCopy": { $0.appPath = otherCopy }
        case "otherBuild":
            {
                $0.stamp = AppBuildStamp(
                    revision: String(repeating: "13579bdf", count: 5),
                    verificationRevision: nil
                )
            }
        case "otherVersion": { $0.version = "1.0.2" }
        case "error": { $0.state = .error }
        default: { _ in }
        }
    if name == "quit" {
        app.afterCheck[1] = { $0.alive.remove($0.pid) }
    } else {
        app.duringCheck[1] = change
    }

    let (outcome, _) = try run(app)

    #expect(!outcome.succeeded)
    let fragment: String =
        switch name {
        case "needsPermission": "now needs permission again"
        case "resumed": "Recording was paused before the update"
        case "paused": "is paused now"
        case "quit": UpdateNowClient.unconfirmed
        case "otherCopy": "A different copy of Recall started"
        case "otherBuild": "build changed while this command was checking it"
        case "otherVersion": "instead of 1.0.1"
        default: "reports a problem"
        }
    #expect(outcome.line.contains(fragment))
    #expect(app.launches == [[.check, .install], [.check]])
}

@Test func finalAnswersAreReportedHonestly() throws {
    let cases: [(AppUpdateReport, Bool)] = [
        (AppUpdateReport(phase: .upToDate, line: "Recall is up to date."), true),
        (AppUpdateReport(phase: .stopped, line: "Recall needs about 616 MB free."), false),
        (AppUpdateReport(phase: .attention, line: "Recall 2.0 needs your review."), false),
        (AppUpdateReport(phase: .unavailable, line: "This copy isn’t signed."), false),
        (
            AppUpdateReport(
                phase: .stopped,
                line: "Recall hasn’t restarted to install 1.0.1 yet.",
                version: "1.0.1"
            ), false
        ),
    ]
    for (final, succeeded) in cases {
        let folder = try Folder()
        defer { folder.remove() }
        let app = FakeApp(folder)
        try app.write()
        app.plan = [checking, final]

        let (outcome, said) = try run(app)

        #expect(outcome == UpdateNowClient.Outcome(succeeded: succeeded, line: final.line))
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
    #expect(UpdateNowClient.answerLimit > UpdateNowRequest.lifetime)

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unready))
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

@Test func aSecondCommandInTheSameMomentNeverMisleadsTheFirst() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")]
    app.alsoAnswer = .cancel

    let (outcome, _) = try run(app)

    #expect(outcome.succeeded)
    #expect(app.answers.count >= 3)
    #expect(app.requests.map(\.action).prefix(3) == [.check, .cancel, .install])
}

@Test func anInstallOverwrittenByAnotherCommandSaysAnUpdateStartedElsewhere() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, downloading]
    app.events[2] = { $0.send(.install, after: 9) }

    let (outcome, _) = try run(app)

    #expect(
        outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.startedElsewhere)
    )
    #expect(app.requests.map(\.action) == [.check, .install])
    #expect(app.session != nil)
}

@Test func anotherCancelEndsTheFirstWaiterWithoutStrandingIt() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, downloading, downloading, downloading, downloading, restarting]
    app.events[6] = { $0.send(.cancel) }

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.check, .install, .cancel])
    #expect(app.alive.contains(app.pid))
}

@Test func aSecondRequestJoinsAndANewSessionIsNeverMistakenForThisOne() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let joined = FakeApp(folder)
    try joined.write()
    joined.plan = installing
    joined.events[5] = { $0.send(.install) }
    let (together, _) = try run(joined)
    #expect(together.succeeded)
    #expect(joined.launches.first == [.check, .install, .install])

    let other = try Folder()
    defer { other.remove() }
    let replaced = FakeApp(other)
    try replaced.write()
    replaced.plan = [checking, downloading, downloading, downloading, restarting]
    replaced.events[5] = { app in
        app.session = UUID()
        app.report = AppUpdateReport(phase: .checking, line: "Checking for updates…")
    }
    let (outcome, _) = try run(replaced)
    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.replaced))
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

@Test func cancelSaysExactlyWhatHappenedAndNeedsNoReadinessCheck() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.control.write(RecordingState(paused: true))
    try app.write()
    app.plan = [checking, downloading]
    _ = try run(app, wait: 1)
    app.signed = false

    let (canceled, _) = try run(app, .cancel)
    #expect(canceled == UpdateNowClient.Outcome(succeeded: true, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.check, .install, .cancel])
    let times = app.requests.map(\.requestedAt)
    #expect(times == times.sorted())
    #expect(Set(times).count == times.count)
    #expect(times.allSatisfy { $0.timeIntervalSince1970 == $0.timeIntervalSince1970.rounded() })
    #expect(try app.control.read().paused)

    let (again, _) = try run(app, .cancel)
    #expect(again == UpdateNowClient.Outcome(succeeded: true, line: "No update was in progress."))
}

@Test func aCancelThatComesTooLateIsRefused() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.report = AppUpdateReport(
        phase: .restarting,
        line: "Recall is restarting now to install 1.0.1. It’s too late to cancel.",
        version: "1.0.1",
        cancelable: false
    )
    app.session = UUID()
    app.plan = [app.report].compactMap { $0 }
    try app.write()

    let (outcome, said) = try run(app, .cancel)

    #expect(
        outcome
            == UpdateNowClient.Outcome(
                succeeded: false,
                line: "Recall is restarting now to install 1.0.1. It’s too late to cancel."
            )
    )
    #expect(said == [outcome.line])
    #expect(app.requests.map(\.action) == [.cancel])
    #expect(app.report?.phase == .restarting)
}

@Test func readinessDecodesAcrossVersions() throws {
    let asked = Date(timeIntervalSince1970: 1_800_000_000)
    let report = AppUpdateReport(
        phase: .available,
        line: "",
        answered: asked,
        answers: [asked - 1, asked],
        readiness: AppUpdateReport.Readiness(request: asked, signed: true, schema: 9, history: true)
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = try encoder.encode(report)
    #expect(try decoder.decode(AppUpdateReport.self, from: data) == report)

    let older = Data(#"{"phase":"available","line":"","answered":"2027-01-15T08:00:00Z"}"#.utf8)
    let decoded = try decoder.decode(AppUpdateReport.self, from: older)
    #expect(decoded.cancelable == nil)
    #expect(decoded.answers == nil)
    #expect(decoded.readiness == nil)
    #expect(decoded.acknowledges(asked))
    #expect(!decoded.acknowledges(asked + 1))

    let damaged = Data(
        #"{"phase":"available","line":"","answers":"x","readiness":{"request":"2027-01-15T08:00:00Z","signed":"yes","schema":"9","history":1,"later":true}}"#
            .utf8
    )
    let partial = try decoder.decode(AppUpdateReport.self, from: damaged)
    #expect(partial.answers == nil)
    #expect(
        partial.readiness
            == AppUpdateReport.Readiness(request: asked, signed: nil, schema: nil, history: nil)
    )
    #expect(partial.readiness?.isComplete == false)

    let noRequest = Data(#"{"phase":"available","line":"","readiness":{"signed":true}}"#.utf8)
    #expect(try decoder.decode(AppUpdateReport.self, from: noRequest).readiness == nil)
}
