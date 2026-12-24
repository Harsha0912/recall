import Foundation
import RecallCore
import RecallStorage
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
private let otherSessionLine =
    "The update running now started after this command looked, so it wasn’t canceled. Run `recall update-now --cancel` again to stop it."
private let changedLine =
    "Recall’s update state changed while this command was asking, so nothing was started. Run `recall update-now --follow` to see what is running."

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

    var box: UpdateNowBox { UpdateNowBox(dataDirectory: data) }

    var pending: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: box.folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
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
    var takesRequests = true
    var libraryAt: Date?
    var report: AppUpdateReport? = AppUpdateReport(phase: .available, line: "")
    var respondsAfter: TimeInterval = 0
    var answerDelay: TimeInterval = 0
    var pendingSince: Date?
    var plan: [AppUpdateReport] = []
    var session: UUID?
    var sessionsStarted = 0
    var held: String?
    var answers: [AppUpdateReport.Answer] = []
    var delayed: [(at: Date, answer: AppUpdateReport.Answer)] = []
    var requests: [UpdateNowRequest] = []
    var launches: [[UpdateNowRequest.Action]] = [[]]
    var comesBack: Launch? = Launch()
    var events: [Int: (FakeApp) -> Void] = [:]
    var alsoAnswer: UpdateNowRequest.Action?
    var duringCheck: [Int: (FakeApp) -> Void] = [:]
    var afterCheck: [Int: (FakeApp) -> Void] = [:]
    var beforeTake: ((FakeApp) -> Void)?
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
        report?.session = session
        report?.requests = takesRequests ? AppUpdateReport.requestsVersion : nil
        report?.answers = answers.isEmpty ? nil : answers
        status.appUpdate = report
        try AppStatusFile.write(status, in: folder.data)
    }

    func send(
        _ action: UpdateNowRequest.Action,
        session: UUID? = nil,
        earlier: TimeInterval = 0
    ) {
        try? folder.box.post(
            UpdateNowRequest(
                action: action,
                requestedAt: now.addingTimeInterval(-earlier),
                launchID: launch,
                session: session
            )
        )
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
        checked = false
        let ready = delayed.filter { $0.at <= now }
        delayed.removeAll { $0.at <= now }
        answers += ready.map(\.answer)
        if folder.pending.isEmpty { pendingSince = nil } else { pendingSince = pendingSince ?? now }
        var handled = false
        if let since = pendingSince, now.timeIntervalSince(since) >= respondsAfter {
            beforeTake?(self)
            beforeTake = nil
            let taken = folder.box.take(launch: launch, now: now)
            for request in taken.expired {
                answers.append(
                    AppUpdateReport.Answer(request: request.id, outcome: .refused, at: now)
                )
            }
            for request in taken.fresh {
                handle(request)
                handled = true
                if let extra = alsoAnswer {
                    alsoAnswer = nil
                    handle(
                        UpdateNowRequest(
                            action: extra,
                            requestedAt: request.requestedAt,
                            launchID: launch
                        )
                    )
                }
            }
        }
        if !handled, session != nil, report?.isRunning == true, !plan.isEmpty {
            report = plan.removeFirst()
        }
        try? write()
        if checked { afterCheck.removeValue(forKey: launches.count - 1)?(self) }
    }

    private func handle(_ request: UpdateNowRequest) {
        requests.append(request)
        launches[launches.count - 1].append(request.action)
        let running = report?.isRunning == true
        var answer = AppUpdateReport.Answer(
            request: request.id,
            outcome: .refused,
            at: now,
            session: session,
            running: running,
            line: changedLine
        )
        switch request.action {
        case .check:
            guard answersChecks else { return }
            let cutoff = request.historyBefore ?? request.requestedAt
            let readable = opened && historyReadable
            answer.outcome = .checked
            answer.line = nil
            answer.readiness = AppUpdateReport.Readiness(
                signed: signed,
                schema: opened ? schema : nil,
                history: readable ? earliest.map { $0 < cutoff } ?? false : nil,
                historyBefore: cutoff
            )
            checked = true
            duringCheck.removeValue(forKey: launches.count - 1)?(self)
        case .start:
            if !running, request.session == session {
                session = UUID()
                sessionsStarted += 1
                if !plan.isEmpty { report = plan.removeFirst() }
                answer.outcome = .started
                answer.session = session
                answer.running = true
                answer.line = nil
            }
        case .join:
            if request.session == session, running {
                answer.outcome = .joined
                answer.line = nil
            } else if request.session == session {
                answer.outcome = .idle
                answer.line = report?.line
            }
        case .cancel:
            if !running, let held {
                answer.outcome = .held
                answer.line = held
            } else if !running {
                answer.outcome = .idle
                answer.line =
                    request.session != nil && request.session == session
                    ? report?.line : "No update was in progress."
            } else if request.session != session {
                answer.line = otherSessionLine
            } else if report?.cancelable == false {
                answer.outcome = .tooLate
                answer.line = report?.line
            } else {
                report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
                plan = []
                answer.outcome = .canceled
                answer.running = false
                answer.line = "Update canceled."
            }
        }
        if answerDelay > 0 {
            delayed.append((now.addingTimeInterval(answerDelay), answer))
        } else {
            answers.append(answer)
        }
    }

    private func relaunch() {
        guard let next = comesBack, now.timeIntervalSince(start) >= next.at else { return }
        pid += 1
        alive.insert(pid)
        launch = UUID()
        launches.append([])
        folder.box.clear()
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
        session = nil
        answers = []
        try? write()
    }

    func client(as stamp: AppBuildStamp? = build, version: String? = nil) -> UpdateNowClient {
        var client = UpdateNowClient(directory: folder.data, thisCopy: thisCopy, build: stamp)
        if let version { client.version = version }
        client.clock = { self.now }
        client.pause = { self.tick($0) }
        client.isRunning = { self.alive.contains($0) }
        return client
    }
}

private func run(
    _ app: FakeApp,
    _ mode: UpdateNowClient.Mode = .update,
    wait: TimeInterval = 600
) throws -> (UpdateNowClient.Outcome, [String]) {
    var said: [String] = []
    let outcome = try app.client().run(mode, wait: wait) { said.append($0) }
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
    "noRequests", "unavailable", "unavailableWithoutRequests", "noControl",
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
    case "noRequests": app.takesRequests = false
    case "unavailable", "unavailableWithoutRequests":
        app.report = AppUpdateReport(
            phase: .unavailable,
            line: "This build of Recall does not include signed updates."
        )
        app.takesRequests = name == "unavailable"
    default: break
    }
    if name != "absent" { try app.write() }
    if name == "stale" { app.now += 600 }
    if name == "noControl" { try FileManager.default.removeItem(at: app.control.fileURL) }
    let before = try? Data(contentsOf: app.control.fileURL)
    let expected: String =
        switch name {
        case "absent", "stale": UpdateNowClient.notRunning
        case "oldBuild", "noRequests": UpdateNowClient.oldBuild
        case "unavailable", "unavailableWithoutRequests": app.report?.line ?? ""
        case "noControl": UpdateNowClient.noControl
        default: UpdateNowClient.otherCopy
        }

    for mode in [UpdateNowClient.Mode.update, .follow, .cancel] {
        let (outcome, said) = try run(app, mode)

        #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: expected))
        #expect(said == [expected])
        #expect(app.ticks == 0)
    }
    #expect((try? Data(contentsOf: app.control.fileURL)) == before)
    #expect(app.requests.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.box.folder.path))
}

@Test func anUnusableRequestFolderIsReportedAndLeftAlone() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try FileManager.default.createDirectory(
        at: folder.box.folder,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o755]
    )
    let theirs = folder.box.folder.appendingPathComponent(UUID().uuidString + ".json")
    try Data("kept".utf8).write(to: theirs)
    try app.write()
    app.plan = installing

    for mode in [UpdateNowClient.Mode.update, .cancel] {
        let (outcome, _) = try run(app, mode)
        #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unsent))
    }
    #expect(app.requests.isEmpty)
    #expect(app.session == nil)
    #expect(try Data(contentsOf: theirs) == Data("kept".utf8))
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
    #expect(folder.pending.isEmpty)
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
    #expect(!outcome.line.contains("still holds history"))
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
    #expect(app.launches == [[.check, .start], [.check]])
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

    let outcome = try client.run(.update, wait: 600) { _ in }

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
    #expect(app.launches == [[.check, .start], [.check]])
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
    app.respondsAfter = UpdateNowClient.answerLimit + 3
    #expect(UpdateNowClient.answerLimit > UpdateNowRequest.lifetime)

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unready))
    #expect(folder.pending.isEmpty)
    for _ in 0..<200 { app.tick(0.5) }
    #expect(app.requests.isEmpty)
    #expect(app.session == nil)
    #expect(app.alive.contains(app.pid))

    let slow = FakeApp(folder)
    try slow.write()
    slow.plan = [checking, AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")]
    slow.respondsAfter = UpdateNowRequest.lifetime - 3
    #expect(try run(slow).0.succeeded)

    let expired = FakeApp(folder)
    try expired.write()
    expired.plan = installing
    expired.respondsAfter = UpdateNowRequest.lifetime + 2
    let (refused, _) = try run(expired)
    #expect(refused == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unready))
    #expect(expired.requests.isEmpty)
    #expect(expired.answers.count == 1)
    #expect(expired.answers.first?.outcome == .refused)
}

@Test(arguments: [UpdateNowClient.Mode.update, .cancel])
func aWithdrawalThatCannotBeConfirmedNeverSaysNothingWasRequested(
    mode: UpdateNowClient.Mode
) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    if mode == .cancel {
        app.session = UUID()
        app.report = downloading
    }
    try app.write()
    app.plan = mode == .cancel ? [downloading] : installing
    var held: Int32 = -1
    let stall: (FakeApp) -> Void = { app in
        held = open(
            app.folder.box.folder.appendingPathComponent(UpdateNowBox.lockName).path,
            O_RDWR | O_CREAT,
            0o600
        )
        flock(held, LOCK_EX)
    }
    if mode == .cancel { app.events[1] = stall } else { app.afterCheck[0] = stall }

    let (outcome, _) = try run(app, mode)

    #expect(
        outcome
            == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unconfirmedRequest)
    )
    #expect(outcome.line.contains("may still act on it"))
    #expect(held >= 0)
    flock(held, LOCK_UN)
    close(held)
    app.tick(0.5)
    #expect(app.sessionsStarted == 0)
    #expect(app.answers.last?.outcome == .refused)
    #expect(folder.pending.isEmpty)
}

@Test func aRequestTheAppTookIsAwaitedRatherThanDisowned() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")]
    app.answerDelay = UpdateNowClient.answerLimit + 4

    let (outcome, _) = try run(app)

    #expect(outcome.succeeded)
    #expect(app.requests.map(\.action) == [.check, .start])

    let silent = FakeApp(folder)
    try silent.write()
    silent.plan = [checking, downloading]
    silent.afterCheck[0] = {
        $0.answerDelay = UpdateNowClient.answerLimit + UpdateNowClient.claimLimit + 5
    }
    let (unconfirmed, _) = try run(silent)
    #expect(
        unconfirmed
            == UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.unconfirmedRequest)
    )
    #expect(silent.sessionsStarted == 1)
    #expect(unconfirmed.line.contains("recall update-now --follow"))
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
    #expect(app.requests.map(\.action).prefix(3) == [.check, .cancel, .start])
    #expect(Set(app.requests.map(\.id)).count == app.requests.count)
}

@Test func aStartThatCrossesAnotherStartIsRefusedAndNeverDoubled() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, downloading]
    app.events[2] = { $0.send(.start, earlier: 1) }

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: changedLine))
    #expect(app.requests.map(\.action) == [.check, .start, .start])
    #expect(app.sessionsStarted == 1)
}

@Test(arguments: ["afterCheck", "beforeCheck"])
func aFollowOrSecondUpdateNeverRevivesACanceledUpdate(scenario name: String) throws {
    for mode in [UpdateNowClient.Mode.follow, .update] {
        let folder = try Folder()
        defer { folder.remove() }
        let app = FakeApp(folder)
        app.session = UUID()
        app.sessionsStarted = 1
        app.report = AppUpdateReport(
            phase: .waiting,
            line: "Recall 1.0.1 is ready to install. Waiting for a short break.",
            version: "1.0.1"
        )
        app.plan = [restarting]
        try app.write()
        let cancel: (FakeApp) -> Void = { app in
            app.report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
            app.plan = []
        }
        if name == "afterCheck" {
            app.afterCheck[0] = cancel
        } else {
            app.beforeTake = cancel
        }

        let (outcome, _) = try run(app, mode)

        #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: "Update canceled."))
        #expect(app.sessionsStarted == 1)
        #expect(!app.requests.contains { $0.action == .start })
        #expect(app.report?.phase == .canceled)
        #expect(app.alive.contains(app.pid))
        #expect(folder.pending.isEmpty)
    }
}

@Test func followNeverStartsAndFollowsOnlyTheRunningUpdate() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let idle = FakeApp(folder)
    idle.report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
    idle.session = UUID()
    try idle.write()
    let (nothing, _) = try run(idle, .follow)
    #expect(
        nothing
            == UpdateNowClient.Outcome(
                succeeded: false,
                line: UpdateNowClient.nothingToFollow + " Update canceled."
            )
    )
    #expect(idle.requests.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.box.folder.path))

    let other = try Folder()
    defer { other.remove() }
    let running = FakeApp(other)
    running.session = UUID()
    running.sessionsStarted = 1
    running.report = downloading
    running.plan = [downloading, restarting]
    try running.write()
    let (followed, said) = try run(running, .follow)
    #expect(followed.succeeded)
    #expect(said.contains(restarting.line))
    #expect(running.launches == [[.check, .join], [.check]])
    #expect(running.sessionsStarted == 1)
}

@Test func anExplicitNewUpdateAfterAConfirmedCancelStarts() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    let canceled = UUID()
    app.session = canceled
    app.sessionsStarted = 1
    app.report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
    try app.write()
    app.plan = installing

    let (outcome, _) = try run(app)

    #expect(outcome.succeeded)
    #expect(app.sessionsStarted == 2)
    #expect(app.requests.first { $0.action == .start }?.session == canceled)
}

@Test func anotherCancelEndsTheFirstWaiterWithoutStrandingIt() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    app.plan = [checking, downloading, downloading, downloading, downloading, restarting]
    app.events[6] = { $0.send(.cancel, session: $0.session) }

    let (outcome, _) = try run(app)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: "Update canceled."))
    #expect(app.requests.map(\.action) == [.check, .start, .cancel])
    #expect(app.alive.contains(app.pid))
}

@Test func aSecondRequestJoinsAndANewSessionIsNeverMistakenForThisOne() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let joined = FakeApp(folder)
    try joined.write()
    joined.plan = installing
    joined.events[5] = { $0.send(.join, session: $0.session) }
    let (together, _) = try run(joined)
    #expect(together.succeeded)
    #expect(joined.launches.first == [.check, .start, .join])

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
    #expect(outcome.line.contains("recall update-now --follow"))
}

@Test func aTimeoutLeavesAVisibleUpdateTheUserCanFollowOrStop() throws {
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
    #expect(outcome.line.contains("recall update-now --follow"))
    #expect(outcome.line.contains("recall update-now --cancel"))
    #expect(app.alive.contains(app.pid))
}

@Test func aTimeoutAfterTheHandoffNeverSuggestsCancel() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    try app.write()
    let handedOff = AppUpdateReport(
        phase: .restarting,
        line: "Recall is restarting now to install 1.0.1. It’s too late to cancel.",
        version: "1.0.1",
        cancelable: false
    )
    app.plan = [checking] + Array(repeating: handedOff, count: 40)

    let (outcome, _) = try run(app, wait: 5)

    #expect(!outcome.succeeded)
    #expect(outcome.line.hasPrefix("Still restarting: " + handedOff.line))
    #expect(!outcome.line.contains("--cancel"))
    #expect(!outcome.line.contains("10-second notice"))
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
    #expect(app.requests.map(\.action) == [.check, .start, .cancel])
    #expect(app.requests.last?.session == app.session)
    let times = app.requests.map(\.requestedAt)
    #expect(times == times.sorted())
    #expect(Set(app.requests.map(\.id)).count == app.requests.count)
    #expect(try app.control.read().paused)

    let (again, _) = try run(app, .cancel)
    #expect(again == UpdateNowClient.Outcome(succeeded: true, line: "No update was in progress."))
    #expect(app.requests.last?.session == app.session)
}

@Test func aCancelWithAnUpdateHeldFailsAndSaysWhatMayStillInstall() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.held =
        "Nothing is running to cancel. Recall 1.0.1 is downloaded and may install when you quit Recall."
    try app.write()

    let (outcome, _) = try run(app, .cancel)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: app.held ?? ""))
}

@Test func aCancelAimedAtAnEndedUpdateNeverStopsANewOne() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    app.session = UUID()
    app.report = downloading
    app.plan = [downloading]
    try app.write()
    app.beforeTake = { app in
        app.session = UUID()
        app.report = checking
    }

    let (outcome, _) = try run(app, .cancel)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: otherSessionLine))
    #expect(app.report?.phase == .checking)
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

@Test func reportsDecodeAcrossVersions() throws {
    let asked = Date(timeIntervalSince1970: 1_800_000_000)
    let id = UUID()
    let report = AppUpdateReport(
        phase: .available,
        line: "",
        session: UUID(),
        cancelable: true,
        requests: AppUpdateReport.requestsVersion,
        answers: [
            AppUpdateReport.Answer(
                request: id,
                outcome: .checked,
                at: asked,
                running: false,
                readiness: AppUpdateReport.Readiness(
                    signed: true,
                    schema: 9,
                    history: true,
                    historyBefore: asked
                )
            )
        ]
    )
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let data = try encoder.encode(report)
    let decoded = try decoder.decode(AppUpdateReport.self, from: data)
    #expect(decoded == report)
    #expect(decoded.answer(to: id)?.readiness?.isComplete == true)
    #expect(decoded.takesRequests)

    let older = Data(#"{"phase":"available","line":"","answered":"2027-01-15T08:00:00Z"}"#.utf8)
    let old = try decoder.decode(AppUpdateReport.self, from: older)
    #expect(!old.takesRequests)
    #expect(old.answers == nil)
    #expect(old.cancelable == nil)

    let mixed = Data(
        """
        {"phase":"available","line":"","requests":7,"answers":[
          {"request":"\(id.uuidString)","outcome":"later","at":"2027-01-15T08:00:00Z","readiness":{"signed":"yes","schema":"9","history":1}},
          {"outcome":"checked"},
          "x"
        ]}
        """.utf8
    )
    let partial = try decoder.decode(AppUpdateReport.self, from: mixed)
    #expect(partial.takesRequests)
    #expect(partial.answers?.count == 1)
    #expect(partial.answer(to: id)?.outcome == .unknown)
    #expect(
        partial.answer(to: id)?.readiness
            == AppUpdateReport.Readiness(signed: nil, schema: nil, history: nil, historyBefore: nil)
    )
    #expect(partial.answer(to: id)?.readiness?.isComplete == false)
}

@Test func updateNowNeverTouchesTheControlFileOrLibraryEvenAcrossARestart() throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    let library = folder.data.appendingPathComponent(RecallDatabase.fileName)
    let libraryBytes = Data("library bytes the command must leave alone".utf8)
    try libraryBytes.write(to: library)
    let raw = Data(
        #"{"callMode":true,"futureSwitch":{"kept":[1,2]},"paused":true,"visualRecordEnabled":false}"#
            .utf8
    )
    try raw.write(to: app.control.fileURL)
    app.state = .paused
    try app.write()
    app.plan = installing

    let (updated, _) = try run(app)
    #expect(updated.succeeded)
    #expect(updated.line.contains("Recording stays paused, as before."))
    #expect(app.launches.count == 2)
    #expect(try Data(contentsOf: app.control.fileURL) == raw)

    let after = app.client(as: nextBuild, version: "1.0.1")
    var outcomes: [UpdateNowClient.Outcome] = []
    for mode in [UpdateNowClient.Mode.follow, .cancel, .update] {
        app.plan = [checking, AppUpdateReport(phase: .upToDate, line: "Recall is up to date.")]
        outcomes.append(try after.run(mode, wait: 600) { _ in })
        #expect(try Data(contentsOf: app.control.fileURL) == raw)
    }
    #expect(
        outcomes == [
            UpdateNowClient.Outcome(succeeded: false, line: UpdateNowClient.nothingToFollow),
            UpdateNowClient.Outcome(succeeded: true, line: "No update was in progress."),
            UpdateNowClient.Outcome(succeeded: true, line: "Recall is up to date."),
        ]
    )
    #expect(app.launches[1] == [.check, .cancel, .check, .start])
    #expect(try Data(contentsOf: library) == libraryBytes)
    let libraryFiles = try FileManager.default.contentsOfDirectory(atPath: folder.data.path)
        .filter { $0.hasPrefix(RecallDatabase.fileName) }
    #expect(libraryFiles == [RecallDatabase.fileName])
}

@Test(arguments: [false, true])
func aCancelSentWhileIdleNeverStopsAnUpdateThatStartsLater(afterCanceled: Bool) throws {
    let folder = try Folder()
    defer { folder.remove() }
    let app = FakeApp(folder)
    let earlier = UUID()
    if afterCanceled {
        app.session = earlier
        app.sessionsStarted = 1
        app.report = AppUpdateReport(phase: .canceled, line: "Update canceled.")
    }
    try app.write()
    app.plan = [downloading]
    app.beforeTake = { app in
        app.session = UUID()
        app.sessionsStarted += 1
        app.report = checking
    }

    let (outcome, _) = try run(app, .cancel)

    #expect(outcome == UpdateNowClient.Outcome(succeeded: false, line: otherSessionLine))
    #expect(app.requests.map(\.session) == [afterCanceled ? earlier : nil])
    #expect(app.report?.phase == .checking)
    #expect(app.sessionsStarted == (afterCanceled ? 2 : 1))
}

@Test func aFullDiskIsNamedInsteadOfTheRequestFolder() {
    for code in [POSIXErrorCode.ENOSPC, .EDQUOT] {
        #expect(UpdateNowClient.unsentLine(POSIXError(code)) == UpdateNowClient.fullDisk)
    }
    for code in [POSIXErrorCode.EIO, .ENOTDIR, .EACCES] {
        #expect(UpdateNowClient.unsentLine(POSIXError(code)) == UpdateNowClient.unsent)
    }
    #expect(UpdateNowClient.fullDisk.contains("disk is full"))
}
