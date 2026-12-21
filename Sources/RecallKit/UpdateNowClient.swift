import Foundation
import RecallCore

package struct UpdateNowClient {
    package struct Outcome: Equatable, Sendable {
        package let succeeded: Bool
        package let line: String

        package init(succeeded: Bool, line: String) {
            self.succeeded = succeeded
            self.line = line
        }
    }

    private struct Followed {
        var last: AppStatus
        var target: String?
        var sawRestart = false
    }

    package static let answerLimit: TimeInterval = 20
    package static let returnLimit: TimeInterval = 120

    package static let notRunning =
        "Recall.app is not running with this data folder. Open Recall, then run this again."
    package static let otherCopy =
        "The running Recall is a different copy or build than this command. Run the `recall` command inside the Recall.app that is running."
    package static let oldBuild =
        "This copy of Recall can’t install updates on request. When a signed release is published, follow the upgrade steps in its release notes."
    package static let noControl =
        "Recall hasn’t finished setting up this data folder. Open Recall and finish setup first."
    package static let noAnswer =
        "Recall didn’t answer, so nothing was requested. It may be busy. Run `recall status`, then try again."
    package static let startedElsewhere =
        "Recall didn’t confirm this request, but an update is running. Run `recall update-now` again to follow it."
    package static let unready =
        "Recall couldn’t confirm that this copy is signed for updates and that its library is open, so nothing was requested. Run `recall status`."
    package static let replaced =
        "Another update request started a new update before this one finished. Run `recall update-now` again to follow it."
    package static let quitEarly =
        "Recall quit before its restart notice for the update. Open Recall from the Applications folder, then run `recall status`."
    package static let notBack =
        "Recall quit to install the update but hasn’t started again. Open Recall from the Applications folder."
    package static let unconfirmed =
        "Recall started again, but it didn’t confirm that its library reopened. Run `recall status`."
    package static let noTarget =
        "Recall restarted, but this command didn’t see which version it was installing, so it can’t confirm the update. Run `recall status`."
    package static let reconnect = "Reconnect open AI connections to use the new version."

    package let directory: URL
    package let thisCopy: String?
    package let build: AppBuildStamp?
    package var version = RecallVersion.current
    package var clock: () -> Date = Date.init
    package var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    package var isRunning: (Int32) -> Bool = AppStatus.processIsRunning
    package var readStatus: (URL) -> AppStatus? = { try? AppStatusFile.read(in: $0) }

    package init(directory: URL, thisCopy: String?, build: AppBuildStamp?) {
        self.directory = directory
        self.thisCopy = thisCopy
        self.build = build
    }

    package func run(
        _ action: UpdateNowRequest.Action,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        let outcome = try request(action, wait: wait, say: say)
        say(outcome.line)
        return outcome
    }

    private var control: RecordingControl { RecordingControl(dataDirectory: directory) }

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
        guard FileManager.default.fileExists(atPath: control.fileURL.path) else {
            return Outcome(succeeded: false, line: Self.noControl)
        }
        if action == .cancel {
            guard let answer = try ask(.cancel, of: app) else {
                return Outcome(succeeded: false, line: Self.noAnswer)
            }
            return canceled(before: before, answer: answer.report)
        }
        if before.phase == .unavailable {
            return Outcome(succeeded: false, line: before.line)
        }
        guard let checked = try ask(.check, of: app),
            let ready = checked.report.readiness, ready.request == checked.asked,
            ready.historyBefore == checked.asked, ready.isComplete
        else {
            return Outcome(succeeded: false, line: Self.unready)
        }
        guard let answer = try ask(.install, of: app) else {
            let now = fresh()
            let running = now?.launchID == launch && now?.appUpdate?.isRunning == true
            return Outcome(succeeded: false, line: running ? Self.startedElsewhere : Self.noAnswer)
        }
        return follow(from: app, ready: ready, answer: answer.report, wait: wait, say: say)
    }

    private func ask(
        _ action: UpdateNowRequest.Action,
        of app: AppStatus,
        historyBefore: Date? = nil
    ) throws -> (asked: Date, report: AppUpdateReport)? {
        guard let launch = app.launchID else { return nil }
        var asked = Date(timeIntervalSince1970: clock().timeIntervalSince1970.rounded(.down))
        try control.update { state in
            if let last = state.updateNow?.requestedAt, last >= asked {
                asked = Date(timeIntervalSince1970: last.timeIntervalSince1970.rounded(.down) + 1)
            }
            state.updateNow = UpdateNowRequest(
                action: action,
                requestedAt: asked,
                launchID: launch,
                historyBefore: action == .check ? historyBefore ?? asked : nil
            )
        }
        let deadline = clock().addingTimeInterval(Self.answerLimit)
        while clock() < deadline, isRunning(app.pid) {
            if let report = acknowledged(asked, launch: launch) { return (asked, report) }
            pause(0.25)
        }
        try control.update { state in
            if state.updateNow?.requestedAt == asked, state.updateNow?.launchID == launch {
                state.updateNow = nil
            }
        }
        return acknowledged(asked, launch: launch).map { (asked, $0) }
    }

    private func acknowledged(_ asked: Date, launch: UUID) -> AppUpdateReport? {
        guard let status = fresh(), status.launchID == launch, let report = status.appUpdate,
            report.acknowledges(asked)
        else { return nil }
        return report
    }

    private func canceled(before: AppUpdateReport, answer: AppUpdateReport) -> Outcome {
        if answer.isRunning, answer.cancelable == false {
            return Outcome(succeeded: false, line: answer.line)
        }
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
        ready: AppUpdateReport.Readiness,
        answer: AppUpdateReport,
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
                return returned(from: app, followed: followed, ready: ready)
            }
            guard clock() < deadline else {
                return Outcome(
                    succeeded: false,
                    line:
                        "Still updating: \(report.line) Recall keeps going and shows a 10-second notice before it restarts. To stop it, run `recall update-now --cancel`."
                )
            }
            pause(0.5)
            if let status = fresh(), status.launchID == app.launchID, let next = status.appUpdate {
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
        followed: Followed,
        ready: AppUpdateReport.Readiness
    ) -> Outcome {
        let deadline = clock().addingTimeInterval(Self.returnLimit)
        var seen: AppStatus?
        while clock() < deadline {
            if let next = fresh(), let id = next.launchID, id != app.launchID {
                seen = next
                if next.state != .starting, next.appUpdate != nil { break }
            }
            pause(0.5)
        }
        guard let next = seen else { return Outcome(succeeded: false, line: Self.notBack) }
        return (try? verify(next, against: app, followed: followed, ready: ready))
            ?? Outcome(succeeded: false, line: Self.unconfirmed)
    }

    private func verify(
        _ next: AppStatus,
        against app: AppStatus,
        followed: Followed,
        ready: AppUpdateReport.Readiness
    ) throws -> Outcome {
        if let refusal = judge(next, against: app, followed: followed, first: next) {
            return refusal
        }
        guard let cutoff = ready.historyBefore,
            let checked = try ask(.check, of: next, historyBefore: cutoff),
            let after = checked.report.readiness, after.request == checked.asked,
            after.historyBefore == cutoff, let schema = after.schema, let history = after.history,
            let latest = fresh(), latest.launchID == next.launchID, isRunning(latest.pid)
        else { return Outcome(succeeded: false, line: Self.unconfirmed) }
        if let refusal = judge(latest, against: app, followed: followed, first: next) {
            return refusal
        }
        func refuse(_ line: String) -> Outcome { Outcome(succeeded: false, line: line) }
        if after.signed != true {
            return refuse(
                "Recall \(latest.version) started, but it didn’t pass the signature check for updates. Run `recall status`."
            )
        }
        if schema != ready.schema {
            return refuse(
                "The library changed from schema \(ready.schema.map(String.init) ?? "unknown") to \(schema), which a one-click update should never do. Run `recall status`."
            )
        }
        if ready.history == true, !history {
            return refuse(
                "Recall \(latest.version) is running, but it no longer shows history recorded before the update. Run `recall status` before recording more."
            )
        }
        var lines = ["Recall \(latest.version) is running from the same copy."]
        lines.append(
            history
                ? "Its library reopened on schema \(schema) and still holds history recorded before the update."
                : "Its library reopened on schema \(schema)."
        )
        if latest.state == .paused { lines.append("Recording stays paused, as before.") }
        lines.append(Self.reconnect)
        return Outcome(succeeded: true, line: lines.joined(separator: " "))
    }

    private func judge(
        _ next: AppStatus,
        against app: AppStatus,
        followed: Followed,
        first: AppStatus
    ) -> Outcome? {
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
        guard next.state != .starting, next.appUpdate != nil else {
            return refuse(Self.unconfirmed)
        }
        guard let target = followed.target else { return refuse(Self.noTarget) }
        guard next.version == target else {
            return refuse(
                "Recall restarted with version \(next.version) instead of \(target). Run `recall status` to see which copy is running."
            )
        }
        guard let stamp = next.buildStamp, !stamp.verificationOnly, stamp != app.buildStamp else {
            return refuse(
                "Recall restarted, but its release build didn’t change, so the update didn’t install."
            )
        }
        guard stamp == first.buildStamp else {
            return refuse(
                "Recall’s build changed while this command was checking it. Run `recall status`."
            )
        }
        let before = followed.last.state
        switch (before, next.state) {
        case (.paused, .paused), (.recording, .recording):
            return nil
        case (.paused, _):
            return refuse(
                "Recording was paused before the update, but Recall isn’t paused now. Pause it again if you need to."
            )
        case (.recording, .paused):
            return refuse(
                "Recall was recording before the update and is paused now. If you paused it during the restart, that is expected. Check `recall status`."
            )
        case (.recording, .needsPermission):
            return refuse(
                "Recall was recording before the update and now needs permission again. Open Recall to check its permissions."
            )
        case (.recording, _):
            return refuse(
                "Recall was recording before the update but isn’t recording now. Run `recall status`."
            )
        default:
            guard before == next.state else {
                return refuse(
                    "Recall’s recording state changed during the update. Run `recall status`."
                )
            }
            return nil
        }
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
