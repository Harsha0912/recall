import CryptoKit
import Darwin
import Foundation

package struct UpdateEnrollment: Codable, Equatable {
    struct Source: Codable, Equatable {
        let revision: String
        let digest: String
    }

    package static let fileName = "update-runner.json"
    static let longest: TimeInterval = 7 * 24 * 60 * 60

    let activate: Bool
    let source: Source
    let notAfter: Date

    package static func read(in directory: URL, at now: Date) throws -> UpdateEnrollment {
        guard
            let data = try UpdateLocalFile.read(
                directory.appendingPathComponent(fileName),
                limit: 4096,
                ownerOnly: true
            )
        else { throw UpdateJournal.Failure.ineligible }
        let enrollment = try UpdateLocalFile.decode(Self.self, data)
        let remaining = enrollment.notAfter.timeIntervalSince(now)
        guard enrollment.activate, remaining.isFinite, remaining > 0, remaining <= longest,
            enrollment.source.revision.wholeMatch(of: /[0-9a-f]{40}/) != nil,
            !enrollment.source.digest.isEmpty
        else { throw UpdateJournal.Failure.ineligible }
        return enrollment
    }

    func admits(_ build: UpdateBuild) -> Bool {
        build.revision == source.revision && build.digest == source.digest
    }
}

struct UpdateRunnerKeys {
    let journal: SymmetricKey
    let activation: SymmetricKey
    let fingerprint: Data

    static func read(in directory: URL) throws -> UpdateRunnerKeys {
        let folder = directory.appendingPathComponent("update-session", isDirectory: true)
        let root = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw UpdateJournal.Failure.unavailable }
        defer { close(root) }
        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
            let data = try UpdateLocalFile.read(
                folder.appendingPathComponent("runner-key"),
                limit: 32,
                ownerOnly: true
            ),
            data.count == 32
        else { throw UpdateJournal.Failure.unavailable }
        let secret = SymmetricKey(data: data)
        func derive(_ purpose: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: secret,
                info: Data(purpose.utf8),
                outputByteCount: 32
            )
        }
        return UpdateRunnerKeys(
            journal: derive("recall-update-runner-journal-v1"),
            activation: derive("recall-update-runner-activation-v1"),
            fingerprint: Data(SHA256.hash(data: data))
        )
    }
}

package struct UpdateRunner {
    package typealias Report = UpdateAutomationReport

    package enum Check: Equatable, Sendable { case passed, pending, failed }

    package struct Probes: Sendable {
        package let search: @Sendable (Date) -> Check
        package let mcp: @Sendable () -> Check

        package init(
            search: @escaping @Sendable (Date) -> Check,
            mcp: @escaping @Sendable () -> Check
        ) {
            self.search = search
            self.mcp = mcp
        }
    }

    private struct Session {
        let enrollment: UpdateEnrollment
        let keys: UpdateRunnerKeys
        let probes: Probes
        let activation: UpdateActivation
    }

    private final class Worker {
        var key: (UpdateEnrollment, Data)?
        var automation: UpdateAutomation?
        var unsettled = false
    }

    let workspace: URL
    let placed: Bool
    let assessment: UpdateAssessment
    var host: UpdateProcessHost
    let probes: Probes?
    var limits = UpdateRecorder.Limits()
    var stepLimit = 12
    var interval: TimeInterval = 2
    private let worker = Worker()

    init(
        workspace: URL,
        placed: Bool,
        assessment: UpdateAssessment,
        platform: UpdateProcessHost.Platform,
        probes: Probes?
    ) {
        self.workspace = workspace
        self.placed = placed
        self.assessment = assessment
        host = UpdateProcessHost(
            workspace: workspace,
            identity: assessment.identity,
            platform: platform
        )
        self.probes = probes
    }

    package init?(info: [String: Any], bundle: URL, dataDirectory: URL, probes: Probes?) {
        guard let channel = try? UpdateChannel(info: info),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: channel.reviewKey),
            bundle.isFileURL, dataDirectory.isFileURL
        else { return nil }
        let workspace = dataDirectory.appendingPathComponent("Current.app", isDirectory: true)
        self.init(
            workspace: dataDirectory,
            placed: bundle.standardizedFileURL.path == workspace.standardizedFileURL.path,
            assessment: UpdateAssessment(
                channel: channel.name,
                publicKey: key,
                identity: UpdateIdentity()
            ),
            platform: .production,
            probes: probes
        )
    }

    private var now: Date { host.platform.now() }

    private func stage() throws -> UpdateStage? {
        try UpdateStage.loadIfPresent(
            in: workspace.appendingPathComponent("pending-update", isDirectory: true),
            assessment: assessment
        )
    }

    private enum Prepared {
        case ready(Session)
        case locked([Report.Blocker])
    }

    private func prepare() -> Prepared {
        let enrollment = try? UpdateEnrollment.read(in: workspace, at: now)
        let keys = try? UpdateRunnerKeys.read(in: workspace)
        var blockers: [Report.Blocker] = []
        if !placed { blockers.append(.workspace) }
        if enrollment == nil { blockers.append(.enrollment) }
        if keys == nil { blockers.append(.activationSession) }
        if probes == nil { blockers.append(.healthProbe) }
        guard blockers.isEmpty, let enrollment, let keys, let probes else {
            return .locked(blockers)
        }
        if let pending = try? stage(), !enrollment.admits(pending.review.payload.installed) {
            return .locked([.enrollment])
        }
        return .ready(
            Session(
                enrollment: enrollment,
                keys: keys,
                probes: probes,
                activation: UpdateActivation(
                    directory: workspace,
                    key: keys.activation,
                    installed: enrollment.source.revision
                )
            )
        )
    }

    private func appReady(_ seen: UpdateProcessHost.Observation) -> Bool {
        guard case .running = seen.runtime, let status = seen.status else { return false }
        return seen.fresh && status.updateReady == true && status.state == .recording
    }

    private func stoppable(_ seen: UpdateProcessHost.Observation) -> Bool {
        guard appReady(seen), let saved = seen.status?.lastSavedAt, let started = seen.started
        else { return false }
        return saved.timeIntervalSince1970 >= started.timeIntervalSince1970.rounded(.down)
    }

    private func automation(_ session: Session) -> UpdateAutomation {
        let host = self.host
        let workspace = self.workspace
        let limits = self.limits
        let worker = self.worker
        let release = (try? stage())?.review.payload
        func schema(_ status: AppStatus?) -> Int? {
            if let reported = status?.databaseSchema { return reported }
            guard let release, status?.buildStamp?.revision == release.candidate.revision
            else { return nil }
            return release.installed.schema
        }
        func observe() throws -> UpdateCoordinator.Status {
            let seen = try host.observe()
            let control = seen.control
            let running = if case .running = seen.runtime { true } else { false }
            let paused =
                control.paused || control.pausedUntil != nil
                || (running && seen.status?.state == .paused)
            let safety: UpdateTransaction.Safety
            if control.callMode {
                safety = .call
            } else if !paused && !control.recordsScreen {
                safety = .unsafeCapture
            } else if running && !seen.fresh, let state = seen.status?.state,
                state != .error && state != .needsPermission
            {
                safety = .uncertain
            } else if running && !paused, let status = seen.status, status.state == .starting,
                let started = seen.started,
                status.message != nil
                    || host.platform.now().timeIntervalSince(started) < limits.health
            {
                safety = .uncertain
                worker.unsettled = true
            } else {
                safety = .safe
            }
            return .init(
                benchmark: .inactive,
                paused: paused,
                safety: safety,
                schema: schema(seen.status),
                runtime: seen.runtime
            )
        }
        let probes = session.probes
        func enrolled() -> Bool {
            (try? UpdateEnrollment.read(in: workspace, at: host.platform.now()))
                == session.enrollment
        }
        let automation = UpdateAutomation(
            directory: workspace,
            key: session.keys.journal,
            assessment: assessment,
            activation: session.activation,
            host: .init(
                now: host.platform.now,
                observe: observe,
                segmentStart: {
                    guard let started = try host.observe().started else {
                        throw UpdateJournal.Failure.ineligible
                    }
                    return Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down))
                },
                idle: { false },
                readiness: { trigger, step in
                    let seen = try host.observe()
                    var quiet = true
                    if case .running = seen.runtime, step == .awaitingConfirmation || step == .stop
                    {
                        quiet = stoppable(seen)
                    }
                    return .init(
                        authorized: trigger == .manual && enrolled(),
                        writesIdle: quiet,
                        exclusionsReady: quiet,
                        fallbackReady: quiet
                    )
                },
                recorder: host.recorder(
                    limits: limits,
                    authorized: enrolled,
                    source: session.enrollment.admits,
                    search: probes.search,
                    mcp: probes.mcp
                )
            )
        )
        automation.stepLimit = stepLimit
        return automation
    }

    private func locked(_ blockers: [Report.Blocker]) -> Report {
        var report = Report(phase: .waiting, wait: .notAuthorized)
        report.blockers = blockers
        if case .running(let build, _) = try? host.observe().runtime {
            report.running = String(build.revision.prefix(12))
        }
        let seconds = now.timeIntervalSince1970.rounded(.down)
        report.checkedAt = seconds.isFinite ? Date(timeIntervalSince1970: seconds) : nil
        do {
            try UpdateWorkerLock.hold(in: workspace) { try report.publish(in: workspace) }
        } catch UpdateJournal.Failure.busy {
            return Report(phase: .waiting, wait: .busy)
        } catch {}
        return report
    }

    private func pass(_ session: Session) -> Report {
        if let key = worker.key, key.0 == session.enrollment, key.1 == session.keys.fingerprint,
            let automation = worker.automation
        {
            return automation.tick()
        }
        try? UpdateCadenceHistory(
            directory: workspace,
            key: session.keys.journal,
            assessment: assessment
        ).bootstrap(at: now)
        let automation = automation(session)
        worker.key = (session.enrollment, session.keys.fingerprint)
        worker.automation = automation
        return automation.tick()
    }

    package func run(window: TimeInterval = 0) -> Report {
        let deadline = now.addingTimeInterval(min(max(window, 0), 300))
        let budget = 3 * (limits.launch + limits.health)
        var held: TimeInterval = 0
        do {
            return try UpdateWorkerLock.hold(in: workspace, name: "update-runner.lock") {
                while true {
                    let began = now
                    let report: Report
                    worker.unsettled = false
                    switch prepare() {
                    case .locked(let blockers): return locked(blockers)
                    case .ready(let session): report = pass(session)
                    }
                    let starting =
                        report.phase == .waiting
                        && (report.wait == .uncertain
                            || (report.wait == .ineligible && worker.unsettled))
                    let waiting = report.phase == .offered || report.phase == .switching
                    if starting { held += max(0, now.timeIntervalSince(began)) + interval }
                    guard starting ? held <= budget : waiting && now < deadline else {
                        return report
                    }
                    host.platform.pause(interval)
                }
            }
        } catch UpdateJournal.Failure.busy {
            return Report(phase: .waiting, wait: .busy)
        } catch {
            return Report(phase: .attention)
        }
    }

    package func currentOffer() -> UpdateActivation.Offer? {
        guard case .ready(let session) = prepare() else { return nil }
        return try? session.activation.current(at: now)
    }

    package func approve(offer: UUID) throws -> UpdateActivation.Offer {
        guard case .ready(let session) = prepare() else { throw UpdateJournal.Failure.ineligible }
        let seen = try host.observe()
        let control = seen.control
        let ready =
            appReady(seen) && !control.callMode && !control.paused && control.recordsScreen
        return try session.activation.request(.manual, expected: offer, at: now) { ready }
    }
}
