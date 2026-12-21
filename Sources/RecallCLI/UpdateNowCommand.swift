import ArgumentParser
import Foundation
import RecallCore
import RecallKit

struct UpdateNowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update-now",
        abstract: "Install the newest signed Recall update, then restart Recall after a short notice.",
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
        let flow = UpdateNowFlow(
            directory: data.directory,
            thisCopy: LoginItemReport.appBundlePath(),
            build: AppBuildStamp(info: Bundle.main.infoDictionary ?? [:])
        )
        let outcome = try flow.run(cancel ? .cancel : .install, wait: wait) { print($0) }
        guard outcome.succeeded else { throw ExitCode.failure }
    }
}

struct UpdateNowFlow {
    struct Outcome: Equatable {
        let succeeded: Bool
        let line: String
    }

    static let answerLimit: TimeInterval = 15
    static let returnLimit: TimeInterval = 90

    static let notRunning =
        "Recall.app is not running with this data folder. Open Recall, then run this again."
    static let otherCopy =
        "The running Recall is a different copy or build than this command. Run the `recall` command inside the Recall.app that is running."
    static let oldBuild =
        "This Recall can’t install updates on request. Install the next release by hand once. After that, `recall update-now` works."
    static let noControl =
        "Recall hasn’t finished setting up this data folder. Open Recall and finish setup first."
    static let noAnswer =
        "Recall didn’t answer the request. It may be busy. Run `recall status`, then try again."
    static let notBack =
        "Recall quit to install the update but hasn’t started again. Open Recall from the Applications folder."
    static let connections =
        "Open AI connections keep the previous version until their app reconnects. Pair again to share screen images."

    let directory: URL
    let thisCopy: String?
    let build: AppBuildStamp?
    var version = RecallVersion.current
    var clock: () -> Date = Date.init
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    var readStatus: (URL) -> AppStatus? = { try? AppStatusFile.read(in: $0) }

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
        guard let status = readStatus(directory), !status.isStale(now: clock(), isRunning: isRunning)
        else { return nil }
        return status
    }

    private func request(
        _ action: UpdateNowRequest.Action,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        guard let app = fresh() else { return Outcome(succeeded: false, line: Self.notRunning) }
        guard let launch = app.launchID, let build, app.buildStamp == build,
            app.version == version, let thisCopy, let path = app.appPath,
            Self.canonical(path) == Self.canonical(thisCopy)
        else { return Outcome(succeeded: false, line: Self.otherCopy) }
        guard let report = app.appUpdate else {
            return Outcome(succeeded: false, line: Self.oldBuild)
        }
        if action == .install, report.phase == .unavailable {
            return Outcome(succeeded: false, line: report.line)
        }
        let control = RecordingControl(dataDirectory: directory)
        guard FileManager.default.fileExists(atPath: control.fileURL.path) else {
            return Outcome(succeeded: false, line: Self.noControl)
        }
        var asked = Date(timeIntervalSince1970: clock().timeIntervalSince1970.rounded(.down))
        try control.update { state in
            if let last = state.updateNow?.requestedAt, last >= asked {
                asked = Date(timeIntervalSince1970: last.timeIntervalSince1970.rounded(.down) + 1)
            }
            state.updateNow = UpdateNowRequest(action: action, requestedAt: asked, launchID: launch)
        }
        guard let answer = answer(asked, launch: launch, pid: app.pid) else {
            return Outcome(succeeded: false, line: Self.noAnswer)
        }
        if action == .cancel {
            return Outcome(
                succeeded: true,
                line: answer.phase == .canceled ? answer.line : "No update was in progress."
            )
        }
        return follow(from: app, launch: launch, asked: asked, first: answer, wait: wait, say: say)
    }

    private func answer(_ asked: Date, launch: UUID, pid: Int32) -> AppUpdateReport? {
        let deadline = clock().addingTimeInterval(Self.answerLimit)
        while clock() < deadline {
            if let status = fresh(), status.launchID == launch, let report = status.appUpdate,
                report.answered == asked
            {
                return report
            }
            guard isRunning(pid) else { return nil }
            pause(0.25)
        }
        return nil
    }

    private func follow(
        from app: AppStatus,
        launch: UUID,
        asked: Date,
        first: AppUpdateReport,
        wait: TimeInterval,
        say: (String) -> Void
    ) -> Outcome {
        let deadline = clock().addingTimeInterval(max(wait, 0))
        var report = first
        var said = ""
        while true {
            if report.answered == asked, let line = finalLine(report) {
                return Outcome(succeeded: report.phase == .upToDate, line: line)
            }
            if report.line != said, !report.line.isEmpty {
                say(report.line)
                said = report.line
            }
            guard isRunning(app.pid) else { return returned(from: app, launch: launch) }
            guard clock() < deadline else {
                return Outcome(
                    succeeded: false,
                    line:
                        "Still updating: \(report.line) Recall finishes on its own. Run `recall update-now` again to follow it."
                )
            }
            pause(0.5)
            if let status = fresh(), status.launchID == launch, let next = status.appUpdate {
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

    private func returned(from app: AppStatus, launch: UUID) -> Outcome {
        let deadline = clock().addingTimeInterval(Self.returnLimit)
        while clock() < deadline {
            if let next = fresh(), next.launchID != nil, next.launchID != launch {
                return verify(next, against: app)
            }
            pause(0.5)
        }
        return Outcome(succeeded: false, line: Self.notBack)
    }

    private func verify(_ next: AppStatus, against app: AppStatus) -> Outcome {
        guard next.version != app.version || next.buildStamp != app.buildStamp else {
            return Outcome(
                succeeded: false,
                line:
                    "Recall restarted, but it is still version \(app.version). The update didn’t install. Try again later."
            )
        }
        var lines = ["Recall \(next.version) is running."]
        if app.state == .paused {
            lines.append(
                next.state == .paused
                    ? "Recording stays paused, as before."
                    : "Recording was paused before the update. Check that it is paused now."
            )
        }
        if let before = app.databaseSchema, let after = next.databaseSchema, before != after {
            lines.append("The library changed from schema \(before) to \(after).")
        }
        if next.state == .error {
            lines.append("Recall reports a problem: \(next.message ?? "run `recall status`.")")
        }
        lines.append(Self.connections)
        return Outcome(succeeded: next.state != .error, line: lines.joined(separator: " "))
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
