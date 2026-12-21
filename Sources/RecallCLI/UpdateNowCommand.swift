import ArgumentParser
import Foundation
import RecallCore
import RecallKeychain
import RecallKit
import RecallServer
import RecallStorage

struct UpdateNowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-now",
        abstract:
            "Install the newest signed Recall update, then restart Recall after a short notice.",
        discussion: """
            Run this only when the person using this Mac asks for it. The running Recall checks \
            its signed update feed, downloads the update, waits until recording, calls and \
            connected apps are safe and nobody is using the keyboard, shows a 10-second notice \
            and restarts. Other apps stay open. Builds without signed updates explain the next \
            step instead.
            """
    )

    @OptionGroup var data: DataOptions

    @Flag(help: "Cancel an update that Recall is checking, downloading or about to install.")
    var cancel = false

    @Option(help: "Seconds to wait for the update to finish before returning.")
    var wait: Double = 600

    func run() throws {
        let directory = data.directory
        var flow = UpdateNowFlow(
            directory: directory,
            thisCopy: LoginItemReport.appBundlePath(),
            build: AppBuildStamp(info: Bundle.main.infoDictionary ?? [:])
        )
        flow.readHistory = { UpdateNowFlow.history(in: directory) }
        let outcome = try flow.run(cancel ? .cancel : .install, wait: wait) { print($0) }
        guard outcome.succeeded else { throw ExitCode.failure }
    }
}

struct UpdateNowFlow {
    struct Outcome: Equatable {
        let succeeded: Bool
        let line: String
    }

    private struct Followed {
        var last: AppStatus
        var target: String?
        var sawRestart = false
    }

    static let answerLimit: TimeInterval = 20
    static let returnLimit: TimeInterval = 120

    static let notRunning =
        "Recall.app is not running with this data folder. Open Recall, then run this again."
    static let otherCopy =
        "The running Recall is a different copy or build than this command. Run the `recall` command inside the Recall.app that is running."
    static let oldBuild =
        "This copy of Recall can’t install updates on request. When a signed release is published, follow the upgrade steps in its release notes."
    static let noControl =
        "Recall hasn’t finished setting up this data folder. Open Recall and finish setup first."
    static let noAnswer =
        "Recall didn’t answer, so nothing was requested. It may be busy. Run `recall status`, then try again."
    static let replaced =
        "Another update request started a new update before this one finished. Run `recall update-now` again to follow it."
    static let quitEarly =
        "Recall quit before its restart notice for the update. Open Recall from the Applications folder, then run `recall status`."
    static let notBack =
        "Recall quit to install the update but hasn’t started again. Open Recall from the Applications folder."
    static let connections =
        "Open AI connections keep the previous version until their app reconnects. Existing screen image approvals stay in place."

    let directory: URL
    let thisCopy: String?
    let build: AppBuildStamp?
    var version = RecallVersion.current
    var clock: () -> Date = Date.init
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    var readStatus: (URL) -> AppStatus? = { try? AppStatusFile.read(in: $0) }
    var readHistory: () -> Int? = { nil }

    static func history(
        in directory: URL,
        keyStore: KeyStore & Sendable = KeychainKeyStore()
    ) -> Int? {
        guard
            let queries = try? ServerSetup.recordedQueries(
                dataDirectory: directory,
                keyStore: keyStore,
                hidingFromClaude: false
            ),
            let page = try? queries.timeline(QueryParameters(["limit": "1"]))
        else { return nil }
        return page.entries.count
    }

    func run(
        _ action: UpdateNowRequest.Action,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        let outcome = try request(action, wait: wait, say: say)
        say(outcome.line)
        return outcome
    }

    private func fresh() -> AppStatus? {
        guard let status = readStatus(directory),
            !status.isStale(now: clock(), isRunning: isRunning)
        else { return nil }
        return status
    }

    private func isThisCopy(_ status: AppStatus) -> Bool {
        guard let thisCopy, let path = status.appPath else { return false }
        return Self.canonical(path) == Self.canonical(thisCopy)
    }

    private func request(
        _ action: UpdateNowRequest.Action,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        guard let app = fresh() else { return Outcome(succeeded: false, line: Self.notRunning) }
        guard let launch = app.launchID, let build, app.buildStamp == build,
            app.version == version, isThisCopy(app)
        else { return Outcome(succeeded: false, line: Self.otherCopy) }
        guard let before = app.appUpdate else {
            return Outcome(succeeded: false, line: Self.oldBuild)
        }
        if action == .install, before.phase == .unavailable {
            return Outcome(succeeded: false, line: before.line)
        }
        let control = RecordingControl(dataDirectory: directory)
        guard FileManager.default.fileExists(atPath: control.fileURL.path) else {
            return Outcome(succeeded: false, line: Self.noControl)
        }
        let history = action == .install ? readHistory() : nil
        var asked = Date(timeIntervalSince1970: clock().timeIntervalSince1970.rounded(.down))
        try control.update { state in
            if let last = state.updateNow?.requestedAt, last >= asked {
                asked = Date(timeIntervalSince1970: last.timeIntervalSince1970.rounded(.down) + 1)
            }
            state.updateNow = UpdateNowRequest(action: action, requestedAt: asked, launchID: launch)
        }
        guard let answer = try answer(asked, launch: launch, pid: app.pid, control: control) else {
            return Outcome(succeeded: false, line: Self.noAnswer)
        }
        if action == .cancel {
            return canceled(before: before, answer: answer)
        }
        return follow(
            from: app,
            launch: launch,
            answer: answer,
            history: history,
            wait: wait,
            say: say
        )
    }

    private func answer(
        _ asked: Date,
        launch: UUID,
        pid: Int32,
        control: RecordingControl
    ) throws -> AppUpdateReport? {
        let deadline = clock().addingTimeInterval(Self.answerLimit)
        while clock() < deadline, isRunning(pid) {
            if let report = acknowledged(asked, launch: launch) { return report }
            pause(0.25)
        }
        try control.update { state in
            if state.updateNow?.requestedAt == asked, state.updateNow?.launchID == launch {
                state.updateNow = nil
            }
        }
        return acknowledged(asked, launch: launch)
    }

    private func acknowledged(_ asked: Date, launch: UUID) -> AppUpdateReport? {
        guard let status = fresh(), status.launchID == launch, let report = status.appUpdate,
            report.answered == asked
        else { return nil }
        return report
    }

    private func canceled(before: AppUpdateReport, answer: AppUpdateReport) -> Outcome {
        if answer.phase == .canceled, answer.session == before.session, before.isRunning {
            return Outcome(succeeded: true, line: answer.line)
        }
        if before.isRunning, answer.session == before.session, !answer.isRunning {
            return Outcome(
                succeeded: false,
                line: "The update finished before it could be canceled. \(answer.line)"
            )
        }
        return Outcome(succeeded: true, line: "No update was in progress.")
    }

    private func follow(
        from app: AppStatus,
        launch: UUID,
        answer: AppUpdateReport,
        history: Int?,
        wait: TimeInterval,
        say: (String) -> Void
    ) -> Outcome {
        let deadline = clock().addingTimeInterval(max(wait, 0))
        let session = answer.session
        var report = answer
        var followed = Followed(last: app)
        var said = ""
        while true {
            guard report.session == session else {
                return Outcome(succeeded: false, line: Self.replaced)
            }
            if let line = finalLine(report) {
                return Outcome(succeeded: report.phase == .upToDate, line: line)
            }
            if [.downloading, .waiting, .restarting].contains(report.phase),
                let target = report.version
            {
                followed.target = target
            }
            if report.phase == .restarting { followed.sawRestart = true }
            if report.line != said, !report.line.isEmpty {
                say(report.line)
                said = report.line
            }
            guard isRunning(app.pid) else {
                guard followed.sawRestart else {
                    return Outcome(succeeded: false, line: Self.quitEarly)
                }
                return returned(from: app, launch: launch, followed: followed, history: history)
            }
            guard clock() < deadline else {
                return Outcome(
                    succeeded: false,
                    line:
                        "Still updating: \(report.line) Recall keeps going and shows a 10-second notice before it restarts. To stop it, run `recall update-now --cancel`."
                )
            }
            pause(0.5)
            if let status = fresh(), status.launchID == launch, let next = status.appUpdate {
                followed.last = status
                report = next
            }
        }
    }

    private func finalLine(_ report: AppUpdateReport) -> String? {
        switch report.phase {
        case .upToDate, .canceled, .stopped, .attention, .unavailable: report.line
        case .available, .checking, .downloading, .waiting, .restarting, .unknown: nil
        }
    }

    private func returned(
        from app: AppStatus,
        launch: UUID,
        followed: Followed,
        history: Int?
    ) -> Outcome {
        let deadline = clock().addingTimeInterval(Self.returnLimit)
        var seen: AppStatus?
        while clock() < deadline {
            if let next = fresh(), let id = next.launchID, id != launch {
                seen = next
                if next.state == .error || (next.state != .starting && next.databaseSchema != nil) {
                    break
                }
            }
            pause(0.5)
        }
        guard let next = seen else { return Outcome(succeeded: false, line: Self.notBack) }
        return verify(next, against: app, followed: followed, history: history)
    }

    private func verify(
        _ next: AppStatus,
        against app: AppStatus,
        followed: Followed,
        history: Int?
    ) -> Outcome {
        func refuse(_ line: String) -> Outcome { Outcome(succeeded: false, line: line) }
        guard isThisCopy(next) else {
            return refuse(
                "A different copy of Recall started after the update. Run `recall status` to see which copy is running."
            )
        }
        if next.state == .error {
            return refuse(
                "Recall started again but reports a problem: \(next.message ?? "run `recall status`.")"
            )
        }
        guard let schema = next.databaseSchema, next.state != .starting else {
            return refuse(
                "Recall started again but hasn’t confirmed that it opened its library. Run `recall status`."
            )
        }
        if next.version == app.version, next.buildStamp == app.buildStamp {
            return refuse(
                "Recall restarted, but it is still version \(app.version). The update didn’t install."
            )
        }
        if let target = followed.target, next.version != target {
            return refuse(
                "Recall restarted with version \(next.version) instead of \(target). Run `recall status` to see which copy is running."
            )
        }
        guard Self.isNewer(next.version, than: app.version) else {
            return refuse(
                "Recall restarted with version \(next.version), which isn’t newer than \(app.version). Run `recall status` to see which copy is running."
            )
        }
        if let before = app.databaseSchema, before != schema {
            return refuse(
                "The library changed from schema \(before) to \(schema), which a one-click update should never do. Run `recall status`."
            )
        }
        let pausedNow = (try? RecordingControl(dataDirectory: directory).read().paused) == true
        let wasPaused = followed.last.state == .paused || pausedNow
        if wasPaused, next.state != .paused {
            return refuse(
                "Recording was paused before the update, but Recall is recording now. Pause it again if you need to."
            )
        }
        guard let after = readHistory() else {
            return refuse(
                "Recall \(next.version) is running, but this command couldn’t read the history to confirm it. Run `recall status`."
            )
        }
        if (history ?? 0) > 0, after == 0 {
            return refuse(
                "Recall \(next.version) is running, but its history looks empty. Run `recall status` before recording more."
            )
        }
        var lines = [
            "Recall \(next.version) is running from the same copy, its library opened and history is readable."
        ]
        if wasPaused { lines.append("Recording stays paused, as before.") }
        lines.append(Self.connections)
        return Outcome(succeeded: true, line: lines.joined(separator: " "))
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            let core = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let next = parts(candidate)
        let now = parts(installed)
        for index in 0..<max(next.count, now.count) {
            let left = index < next.count ? next[index] : 0
            let right = index < now.count ? now[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
