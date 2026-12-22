import Foundation
import RecallCore

package struct UpdateNowClient {
    package enum Mode: Equatable, Sendable {
        case update
        case follow
        case cancel
    }

    package struct Outcome: Equatable, Sendable {
        package let succeeded: Bool
        package let line: String

        package init(succeeded: Bool, line: String) {
            self.succeeded = succeeded
            self.line = line
        }
    }

    private enum Intent {
        case start(after: UUID?)
        case join(UUID)
    }

    private enum Reply {
        case answered(UpdateNowRequest, AppUpdateReport.Answer, AppUpdateReport)
        case withdrawn
        case unconfirmed
    }

    private struct Unsent: Error { let line: String }

    private struct Followed {
        var last: AppStatus
        var target: String?
        var sawRestart = false
    }

    package static let answerLimit: TimeInterval = 20
    package static let claimLimit: TimeInterval = 10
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
    package static let unsent =
        "Recall’s private folder for update requests isn’t usable, so nothing was requested. Run `recall status`."
    package static let fullDisk =
        "This Mac’s disk is full, so the request couldn’t be sent and nothing was requested. Free up some space, then try again. An update that is already running continues."

    static func unsentLine(_ error: any Error) -> String {
        guard let code = (error as? POSIXError)?.code, [.ENOSPC, .EDQUOT].contains(code) else {
            return unsent
        }
        return fullDisk
    }

    package static let unconfirmedRequest =
        "Recall didn’t confirm this request and may still act on it. Run `recall update-now --follow` to see whether an update is running."
    package static let unready =
        "Recall couldn’t confirm that this copy is signed for updates and that its library is open, so nothing was requested. Run `recall status`."
    package static let changed =
        "Recall’s update state changed while this command was asking, so nothing was started. Run `recall update-now --follow` to see what is running."
    package static let nothingToFollow = "No update is running."
    package static let nothingToCancel = "No update was in progress."
    package static let replaced =
        "Another update request started a new update before this one finished. Run `recall update-now --follow` to follow it."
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
        _ mode: Mode,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        let outcome: Outcome
        do {
            outcome = try request(mode, wait: wait, say: say)
        } catch let error as Unsent {
            outcome = refuse(error.line)
        }
        say(outcome.line)
        return outcome
    }

    private var box: UpdateNowBox { UpdateNowBox(dataDirectory: directory) }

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

    private func refuse(_ line: String) -> Outcome { Outcome(succeeded: false, line: line) }

    private func request(
        _ mode: Mode,
        wait: TimeInterval,
        say: (String) -> Void
    ) throws -> Outcome {
        guard let app = fresh() else { return refuse(Self.notRunning) }
        guard app.launchID != nil, let build, app.buildStamp == build, app.version == version,
            isThisCopy(app)
        else { return refuse(Self.otherCopy) }
        guard let before = app.appUpdate else { return refuse(Self.oldBuild) }
        if before.phase == .unavailable { return refuse(before.line) }
        guard before.takesRequests else { return refuse(Self.oldBuild) }
        guard
            FileManager.default.fileExists(
                atPath: RecordingControl(dataDirectory: directory).fileURL.path
            )
        else { return refuse(Self.noControl) }
        if mode == .cancel { return try cancel(app: app, before: before) }
        let intent: Intent
        if before.isRunning, let session = before.session {
            intent = .join(session)
        } else if mode == .follow {
            return refuse(
                [Self.nothingToFollow, before.line].filter { !$0.isEmpty }.joined(separator: " ")
            )
        } else {
            intent = .start(after: before.session)
        }
        let checked: (UpdateNowRequest, AppUpdateReport.Answer, AppUpdateReport)
        switch try ask(.check, of: app) {
        case .answered(let request, let answer, let report): checked = (request, answer, report)
        case .withdrawn, .unconfirmed: return refuse(Self.unready)
        }
        guard checked.1.outcome == .checked, let ready = checked.1.readiness,
            ready.historyBefore == checked.0.historyBefore, ready.isComplete
        else { return refuse(Self.unready) }
        let reply: Reply
        switch intent {
        case .join(let session):
            guard checked.1.session == session, checked.1.running == true else {
                return ended(session, report: checked.2)
            }
            reply = try ask(.join, of: app, session: session)
        case .start(let after):
            guard checked.1.session == after, checked.1.running == false else {
                return refuse(Self.changed)
            }
            reply = try ask(.start, of: app, session: after)
        }
        switch reply {
        case .withdrawn: return refuse(Self.noAnswer)
        case .unconfirmed: return refuse(Self.unconfirmedRequest)
        case .answered(_, let answer, let report):
            switch answer.outcome {
            case .started, .joined:
                guard let session = answer.session else { return refuse(Self.changed) }
                return follow(
                    from: app,
                    ready: ready,
                    session: session,
                    report: report,
                    wait: wait,
                    say: say
                )
            case .idle:
                guard case .join(let session) = intent else {
                    return refuse(answer.line ?? Self.changed)
                }
                return ended(session, report: report, line: answer.line)
            default:
                return refuse(answer.line ?? Self.changed)
            }
        }
    }

    private func ended(
        _ session: UUID,
        report: AppUpdateReport,
        line: String? = nil
    ) -> Outcome {
        guard report.session == session, !report.isRunning else { return refuse(Self.changed) }
        return Outcome(succeeded: report.phase == .upToDate, line: line ?? report.line)
    }

    private func cancel(app: AppStatus, before: AppUpdateReport) throws -> Outcome {
        switch try ask(.cancel, of: app, session: before.session) {
        case .withdrawn: return refuse(Self.noAnswer)
        case .unconfirmed: return refuse(Self.unconfirmedRequest)
        case .answered(_, let answer, _):
            switch answer.outcome {
            case .canceled:
                return Outcome(succeeded: true, line: answer.line ?? "Update canceled.")
            case .idle where !before.isRunning:
                return Outcome(succeeded: true, line: Self.nothingToCancel)
            case .idle:
                return refuse(
                    "The update finished before it could be canceled. \(answer.line ?? "")"
                        .trimmingCharacters(in: .whitespaces)
                )
            default:
                return refuse(answer.line ?? Self.noAnswer)
            }
        }
    }

    private func ask(
        _ action: UpdateNowRequest.Action,
        of app: AppStatus,
        session: UUID? = nil,
        historyBefore: Date? = nil
    ) throws -> Reply {
        guard let launch = app.launchID else { return .withdrawn }
        let asked = clock()
        let second = Date(timeIntervalSince1970: asked.timeIntervalSince1970.rounded(.down))
        let request = UpdateNowRequest(
            action: action,
            requestedAt: asked,
            launchID: launch,
            session: session,
            historyBefore: action == .check ? historyBefore ?? second : nil
        )
        do { try box.post(request) } catch { throw Unsent(line: Self.unsentLine(error)) }
        if let reply = waitForAnswer(request, launch: launch, pid: app.pid, for: Self.answerLimit) {
            return reply
        }
        guard box.withdraw(request.id) != .withdrawn else { return .withdrawn }
        return waitForAnswer(request, launch: launch, pid: app.pid, for: Self.claimLimit)
            ?? .unconfirmed
    }

    private func waitForAnswer(
        _ request: UpdateNowRequest,
        launch: UUID,
        pid: Int32,
        for limit: TimeInterval
    ) -> Reply? {
        let deadline = clock().addingTimeInterval(limit)
        while true {
            if let status = fresh(), status.launchID == launch, let report = status.appUpdate,
                let answer = report.answer(to: request.id)
            {
                return .answered(request, answer, report)
            }
            guard clock() < deadline, isRunning(pid) else { return nil }
            pause(0.25)
        }
    }

    private func follow(
        from app: AppStatus,
        ready: AppUpdateReport.Readiness,
        session: UUID,
        report first: AppUpdateReport,
        wait: TimeInterval,
        say: (String) -> Void
    ) -> Outcome {
        let deadline = clock().addingTimeInterval(max(wait, 0))
        var report = first
        var followed = Followed(last: app)
        var said = ""
        while true {
            guard report.session == session else { return refuse(Self.replaced) }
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
                guard followed.sawRestart else { return refuse(Self.quitEarly) }
                return returned(from: app, followed: followed, ready: ready)
            }
            guard clock() < deadline else { return refuse(stillGoing(report)) }
            pause(0.5)
            if let status = fresh(), status.launchID == app.launchID, let next = status.appUpdate {
                followed.last = status
                report = next
            }
        }
    }

    private func stillGoing(_ report: AppUpdateReport) -> String {
        guard report.cancelable != false else {
            return
                "Still restarting: \(report.line) Run `recall status` in a minute to see the new version."
        }
        return
            "Still updating: \(report.line) Recall keeps going and shows a 10-second notice before it restarts. To keep following it, run `recall update-now --follow`. To stop it, run `recall update-now --cancel`."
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
        guard let next = seen else { return refuse(Self.notBack) }
        return (try? verify(next, against: app, followed: followed, ready: ready))
            ?? refuse(Self.unconfirmed)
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
        guard next.appUpdate?.takesRequests == true, let cutoff = ready.historyBefore,
            case .answered(_, let answer, _) = try ask(.check, of: next, historyBefore: cutoff),
            answer.outcome == .checked, let after = answer.readiness,
            after.historyBefore == cutoff, let schema = after.schema, let history = after.history,
            let latest = fresh(), latest.launchID == next.launchID, isRunning(latest.pid)
        else { return refuse(Self.unconfirmed) }
        if let refusal = judge(latest, against: app, followed: followed, first: next) {
            return refusal
        }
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
