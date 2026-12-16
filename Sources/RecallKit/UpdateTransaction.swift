import Foundation

struct UpdateBuild: Equatable, Sendable, Codable {
    let version: String
    let revision: String
    let digest: String
    let bundleID: String
    let team: String
    let permissionIdentity: String
    let schema: Int

    var complete: Bool {
        [version, revision, digest, bundleID, team, permissionIdentity].allSatisfy {
            $0.utf8.count <= 512 && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } && schema > 0
    }
}

struct UpdateCheck: Sendable {
    enum Trigger: Sendable {
        case manual
        case daily(lastCheck: Date?)
    }

    enum Benchmark: Equatable, Sendable, Codable {
        case inactive
        case active(since: Date)
        case unknown
    }

    enum Decision: Equatable, Sendable {
        case notDue, baseline, uncertain, current, unreviewed, incompatible, eligible
    }

    struct Approval: Equatable, Sendable {
        let installed: UpdateBuild
        let candidate: UpdateBuild
    }

    let installed: UpdateBuild
    let candidate: UpdateBuild
    let approval: Approval?
    let benchmark: Benchmark

    func decision(at now: Date, trigger: Trigger) -> Decision {
        let day: TimeInterval = 24 * 60 * 60
        guard now.timeIntervalSince1970.isFinite else { return .uncertain }
        switch benchmark {
        case .unknown: return .uncertain
        case .active(let start):
            guard start.timeIntervalSince1970.isFinite, now.timeIntervalSince(start) >= day
            else { return .baseline }
        case .inactive: break
        }
        if case .daily(let last?) = trigger,
            !last.timeIntervalSince1970.isFinite || !(now.timeIntervalSince(last) >= day)
        {
            return .notDue
        }
        guard installed.complete, candidate.complete else { return .uncertain }
        if installed == candidate { return .current }
        guard approval == Approval(installed: installed, candidate: candidate) else {
            return .unreviewed
        }
        guard installed.digest != candidate.digest,
            installed.bundleID == candidate.bundleID, installed.team == candidate.team,
            installed.permissionIdentity == candidate.permissionIdentity,
            installed.schema == candidate.schema
        else { return .incompatible }
        return .eligible
    }
}

struct UpdateTransaction: Sendable, Codable {
    enum Safety: Sendable {
        case safe, call, unsafeCapture, uncertain
    }

    enum LaunchFailure: Error {
        case notStarted
    }

    enum Runtime: Equatable, Sendable {
        case stopped
        case running(build: UpdateBuild, launchID: UUID)
        case unknown
    }

    struct Observation: Sendable {
        let time: Date
        let safety: Safety
        let verifiedInstalled: UpdateBuild?
        let verifiedAlternate: UpdateBuild?
        let schema: Int?
        let runtime: Runtime
    }

    struct Health: Sendable {
        let launchID: UUID
        let firstCapture: Date?
        let searchPassed: Bool
        let mcpPassed: Bool
    }

    struct Segment: Equatable, Sendable, Codable {
        let build: UpdateBuild
        let start: Date
    }

    struct Transition: Equatable, Sendable, Codable {
        let previous: Segment
        let candidate: UpdateBuild
        let lastCapture: Date
        let next: Segment

        var captureGap: TimeInterval { next.start.timeIntervalSince(lastCapture) }

        func containsPreviousInterval(from: Date, to: Date) -> Bool {
            previous.start <= from && from < to && to <= lastCapture
        }
    }

    enum Step: Equatable, Sendable, Codable {
        case awaitingConfirmation, stop, exchange, launch, verify
        case stopForRollback, restore, relaunch, verifyRecovery
        case needsAttention
        case updated(Transition), rolledBack(Transition), cancelled
    }

    let previous: Segment
    let candidate: UpdateBuild
    let originalLaunch: UUID
    private(set) var step: Step = .stop
    private(set) var lastObservation: Date
    private(set) var deferredForCallAt: Date?
    private var lastCapture: Date?
    private(set) var activeLaunch: UUID?
    private var launchRequestedAt: Date?

    init?(
        check: UpdateCheck,
        trigger: UpdateCheck.Trigger,
        segment: Segment,
        observation: Observation,
        awaitingConfirmation: Bool = false
    ) {
        guard check.decision(at: observation.time, trigger: trigger) == .eligible,
            segment.build.complete, segment.build == check.installed,
            segment.start.timeIntervalSince1970.isFinite,
            segment.start <= observation.time,
            case .running(let build, let id) = observation.runtime, build == check.installed,
            observation.safety == .safe, observation.schema == build.schema,
            observation.verifiedInstalled == build,
            observation.verifiedAlternate == check.candidate
        else { return nil }
        if awaitingConfirmation { step = .awaitingConfirmation }
        previous = segment
        candidate = check.candidate
        originalLaunch = id
        lastObservation = observation.time
    }

    var continuation: Segment? {
        switch step {
        case .updated(let change), .rolledBack(let change): change.next
        case .cancelled: previous
        default: nil
        }
    }

    mutating func cancelBeforeDispatch(at time: Date) {
        step = .cancelled
        activeLaunch = originalLaunch
        lastObservation = time
    }

    mutating func requireStopConfirmation() {
        deferredForCallAt = nil
        step = .awaitingConfirmation
    }

    mutating func deferForCall(at time: Date) {
        lastObservation = time
        deferredForCallAt = time
    }

    mutating func confirmStop(at time: Date) {
        step = .stop
        lastObservation = time
    }

    mutating func recordLaunchIntent(at time: Date) {
        lastObservation = time
    }

    mutating func advance(
        _ observation: Observation,
        stoppedAtLastCapture: Date? = nil,
        health: Health? = nil,
        launchFailure: LaunchFailure? = nil,
        rollbackSafe: Bool = false,
        forwardAuthorized: Bool = true
    ) {
        switch step {
        case .updated, .rolledBack, .cancelled, .needsAttention: return
        default: break
        }
        let pending = step
        step = .needsAttention
        guard observation.time >= lastObservation, observation.time.timeIntervalSince1970.isFinite,
            observation.safety == .safe, observation.schema == previous.build.schema
        else { return }
        let before = lastObservation
        lastObservation = observation.time
        let original =
            observation.verifiedInstalled == previous.build
            && observation.verifiedAlternate == candidate
        let replaced =
            observation.verifiedInstalled == candidate
            && observation.verifiedAlternate == previous.build
        if launchFailure == .notStarted {
            guard pending == .launch, observation.runtime == .stopped, health == nil,
                replaced, rollbackSafe
            else { return }
            step = .restore
            return
        }
        switch (pending, observation.runtime) {
        case (.stop, .stopped), (.awaitingConfirmation, .stopped):
            guard original else { return }
            guard let capture = stoppedAtLastCapture, capture >= previous.start,
                capture <= observation.time
            else { return }
            lastCapture = capture
            if pending == .stop && forwardAuthorized {
                step = .exchange
            } else if rollbackSafe {
                step = .relaunch
            }
        case (.exchange, .stopped) where !forwardAuthorized && original && rollbackSafe:
            step = .relaunch
        case (.exchange, .stopped) where replaced:
            if forwardAuthorized { step = .launch } else if rollbackSafe { step = .restore }
        case (.launch, .stopped), (.verify, .stopped):
            if !forwardAuthorized && replaced && rollbackSafe { step = .restore }
        case (.launch, .running(let build, let id)) where replaced && build == candidate:
            guard id != originalLaunch else { return }
            launchRequestedAt = before
            activeLaunch = id
            if forwardAuthorized { step = .verify } else if rollbackSafe { step = .stopForRollback }
        case (.stopForRollback, .stopped) where replaced && rollbackSafe:
            step = .restore
        case (.restore, .stopped) where original:
            step = .relaunch
        case (.relaunch, .running(let build, let id)) where original && build == previous.build:
            guard id != originalLaunch, id != activeLaunch else { return }
            launchRequestedAt = before
            activeLaunch = id
            step = .verifyRecovery
        case (.verify, .running(let build, let id)), (.verifyRecovery, .running(let build, let id)):
            let recovering = pending == .verifyRecovery
            guard recovering ? original : replaced,
                build == observation.verifiedInstalled, id == activeLaunch, let lastCapture,
                let launchRequestedAt
            else { return }
            if !recovering && !forwardAuthorized {
                if rollbackSafe { step = .stopForRollback }
                return
            }
            guard let health, health.launchID == id else { return }
            if let capture = health.firstCapture {
                guard capture >= launchRequestedAt, capture <= observation.time else { return }
            }
            guard let capture = health.firstCapture, health.searchPassed, health.mcpPassed
            else {
                if !recovering && rollbackSafe { step = .stopForRollback }
                return
            }
            let transition = Transition(
                previous: previous,
                candidate: candidate,
                lastCapture: lastCapture,
                next: Segment(build: recovering ? previous.build : candidate, start: capture)
            )
            step = recovering ? .rolledBack(transition) : .updated(transition)
        default: return
        }
    }
}
