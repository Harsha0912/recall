import CryptoKit
import Darwin
import Foundation
import RecallStorage
import Testing

@testable import RecallKit

private enum InspectionFailure: Error {
    case staging, unchangedRevision, unexpectedDecision, signatureControl, exchangeTrial
}

private func stagingDirectory(_ token: String) throws -> URL {
    guard let id = UUID(uuidString: token), id.uuidString == token else {
        throw InspectionFailure.staging
    }
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let count = confstr(Int32(_CS_DARWIN_USER_TEMP_DIR), &buffer, Int(PATH_MAX))
    guard count > 1, count <= buffer.count, let path = realpath(buffer, nil) else {
        throw InspectionFailure.staging
    }
    defer { free(path) }
    let directory = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        .appendingPathComponent("update-inspection-" + id.uuidString, isDirectory: true)
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw InspectionFailure.staging }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
        throw InspectionFailure.staging
    }
    return directory
}

private func checkSignatureControls(_ directory: URL, candidate: URL) throws {
    let verifier = UpdateIdentity()
    let files = FileManager.default
    let seal = "Contents/_CodeSignature/CodeResources"
    let cli = "Contents/MacOS/recall"
    let paths = Set(try files.subpathsOfDirectory(atPath: candidate.path))
    guard paths.contains(seal), paths.contains(cli) else {
        throw InspectionFailure.signatureControl
    }

    for name in ["MissingSeal.app", "TamperedCLI.app"] {
        let control = directory.appendingPathComponent(name, isDirectory: true)
        do {
            _ = try verifier.inspect(bundle: control)
            throw InspectionFailure.signatureControl
        } catch UpdateIdentity.Failure.invalidSignature {}

        let expected = name == "MissingSeal.app" ? paths.subtracting([seal]) : paths
        guard Set(try files.subpathsOfDirectory(atPath: control.path)) == expected else {
            throw InspectionFailure.signatureControl
        }
        for path in expected.union(["."]) {
            let original = candidate.appendingPathComponent(path)
            let staged = control.appendingPathComponent(path)
            var lhs = stat()
            var rhs = stat()
            guard lstat(original.path, &lhs) == 0, lstat(staged.path, &rhs) == 0,
                lhs.st_mode == rhs.st_mode, lhs.st_uid == rhs.st_uid, lhs.st_gid == rhs.st_gid
            else { throw InspectionFailure.signatureControl }
            switch lhs.st_mode & S_IFMT {
            case S_IFDIR:
                continue
            case S_IFLNK:
                guard
                    try files.destinationOfSymbolicLink(atPath: original.path)
                        == files.destinationOfSymbolicLink(atPath: staged.path)
                else { throw InspectionFailure.signatureControl }
            case S_IFREG:
                if name == "TamperedCLI.app", path == cli {
                    var bytes = try Data(contentsOf: original)
                    guard bytes.count > 4096 else { throw InspectionFailure.signatureControl }
                    bytes[4096] ^= 1
                    guard try Data(contentsOf: staged) == bytes else {
                        throw InspectionFailure.signatureControl
                    }
                } else if !files.contentsEqual(atPath: original.path, andPath: staged.path) {
                    throw InspectionFailure.signatureControl
                }
            default:
                throw InspectionFailure.signatureControl
            }
        }
    }
}

private struct Inspection: Encodable {
    let installedRevision: String
    let candidateRevision: String
    let installedSchema: Int
    let candidateSchema: Int
    let sameTeam: Bool
    let samePermissions: Bool
    let compatibleIncludingFeatures: Bool
    let manual: String
    let daily: String
    let rejectedMissingSealAndTamperedCLI: Bool
}

private struct ReviewInspection: Encodable {
    let decisions: [String: String]
    let installedSequence: UInt64
    let reservedSequence: UInt64
}

private func inspectFixtureReview(
    installed: URL,
    candidate: URL,
    old: UpdateBuild,
    new: UpdateBuild,
    now: Date,
    temporaryRoot: URL,
    identity: UpdateIdentity = UpdateIdentity()
) throws -> ReviewInspection {
    let signer = Curve25519.Signing.PrivateKey()
    let gate = UpdateAssessment(channel: "fixture", publicKey: signer.publicKey, identity: identity)
    let yesterday = now.addingTimeInterval(-86_400)
    let due = UpdateCheck.Trigger.daily(lastCheck: yesterday)
    let benchmark = UpdateCheck.Benchmark.active(since: yesterday)
    var history = UpdateAssessment.History(
        installedSequence: 1,
        highWater: 1,
        lastObserved: yesterday
    )
    func payload(_ target: UInt64) -> UpdateAssessment.Review {
        .init(
            channel: gate.channel,
            installed: old,
            candidate: new,
            installedSequence: 1,
            candidateSequence: target,
            issuedAt: Int64(yesterday.timeIntervalSince1970),
            expiresAt: Int64(now.timeIntervalSince1970) + 60
        )
    }
    let review = payload(2)
    let bytes = try review.signingBytes()
    let signed = try UpdateAssessment.SignedReview(
        payload: review,
        signature: signer.signature(for: bytes)
    )
    let foreign = try UpdateAssessment.SignedReview(
        payload: review,
        signature: Curve25519.Signing.PrivateKey().signature(for: bytes)
    )
    let modified = UpdateAssessment.SignedReview(payload: payload(3), signature: signed.signature)
    var decisions: [String: String] = [:]
    func verify(
        _ name: String,
        _ approval: UpdateAssessment.SignedReview?,
        _ expected: UpdateAssessment.Decision,
        trigger: UpdateCheck.Trigger = .manual,
        paused: Bool = false,
        safety: UpdateTransaction.Safety = .safe,
        offset: TimeInterval = 0
    ) throws {
        let report = try gate.assess(
            installed: installed,
            candidate: candidate,
            review: approval,
            history: history,
            trigger: trigger,
            benchmark: benchmark,
            now: now.addingTimeInterval(offset),
            schema: old.schema,
            paused: paused,
            safety: safety
        )
        guard report.installed == old, report.candidate == new, report.decision == expected
        else { throw InspectionFailure.unexpectedDecision }
        decisions[name] = String(describing: report.decision)
    }

    try verify("firstDay", signed, .baseline, offset: -1)
    let early = UpdateCheck.Trigger.daily(lastCheck: yesterday.addingTimeInterval(1))
    try verify("earlyDaily", signed, .notDue, trigger: early)
    try verify("dueDaily", signed, .eligible(sequence: 2), trigger: due)
    try verify("paused", signed, .paused, paused: true)
    try verify("unknownSafety", signed, .uncertain, safety: .uncertain)
    try verify("activeCall", signed, .call, safety: .call)
    try verify("unsafeCapture", signed, .unsafeCapture, trigger: due, safety: .unsafeCapture)
    try verify("unsigned", nil, .unreviewed)
    try verify("untrusted", foreign, .unreviewed)
    try verify("modified", modified, .unreviewed)

    let folder = temporaryRoot.appendingPathComponent(
        "review-" + UUID().uuidString,
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: folder,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    let report: ReviewInspection
    do {
        let key = SymmetricKey(size: .bits256)
        let launch = UUID()
        let journal = UpdateJournal(directory: folder, key: key, assessment: gate)
        let stop = try journal.reserve(
            from: .bootstrap(history: history, launchID: launch),
            installed: installed,
            candidate: candidate,
            review: signed,
            trigger: .manual,
            benchmark: benchmark,
            paused: false,
            segment: .init(build: old, start: yesterday),
            observation: .init(
                time: now,
                safety: .safe,
                verifiedInstalled: old,
                verifiedAlternate: new,
                schema: old.schema,
                runtime: .running(build: old, launchID: launch)
            )
        )
        let reopened = UpdateJournal(directory: folder, key: key, assessment: gate)
        guard let saved = try reopened.current(), saved.id == stop.id,
            saved.transaction.step == .stop, saved.transaction.previous.build == old,
            saved.transaction.candidate == new, let sequence = saved.sequence,
            sequence.installed == 1, sequence.highWater == 2
        else { throw InspectionFailure.unexpectedDecision }
        decisions["manualReservation"] = String(describing: saved.transaction.step)
        history = .init(
            installedSequence: sequence.installed,
            highWater: sequence.highWater,
            lastObserved: saved.transaction.lastObservation
        )
        try verify("replay", signed, .replay, trigger: due)
        report = ReviewInspection(
            decisions: decisions,
            installedSequence: sequence.installed,
            reservedSequence: sequence.highWater
        )
    } catch {
        try FileManager.default.removeItem(at: folder)
        throw error
    }
    try FileManager.default.removeItem(at: folder)
    return report
}

private struct ExchangeEvidence: Encodable {
    let syntheticHealth: Bool
    let firstDayDeferred: Bool
    let dailyDeadlinePreserved: Bool
    let dailyRollbackRevision: String
    let manualUpdateRevision: String
    let atomicExchanges: Int
    let retainedTransitions: Int
    let syntheticGapSeconds: [TimeInterval]
    let dailyIntervalSeconds: TimeInterval
    let benchmarkMarkerPreserved: Bool
}

private func trialOnCopies(
    folder: URL,
    old: UpdateBuild,
    new: UpdateBuild,
    now: Date
) throws -> ExchangeEvidence {
    typealias Tx = UpdateTransaction
    let installed = folder.appendingPathComponent("Current.app", isDirectory: true)
    let alternate = folder.appendingPathComponent("Alternate.app", isDirectory: true)
    let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw InspectionFailure.staging }
    defer { close(fd) }
    let marker = folder.appendingPathComponent("benchmark")
    let history = Data("synthetic benchmark history".utf8)
    try history.write(to: marker, options: .withoutOverwriting)
    let key = SymmetricKey(size: .bits256)
    let signer = Curve25519.Signing.PrivateKey()
    let gate = UpdateAssessment(channel: "trial", publicKey: signer.publicKey)
    var journal: UpdateJournal { UpdateJournal(directory: folder, key: key, assessment: gate) }
    var cadence: UpdateCadenceHistory {
        UpdateCadenceHistory(directory: folder, key: key, assessment: gate)
    }
    let start = now.addingTimeInterval(-86_400)
    try cadence.bootstrap(at: start)
    let check = UpdateCheck(
        installed: old,
        candidate: new,
        approval: .init(installed: old, candidate: new),
        benchmark: .active(since: start)
    )
    var expected: [Tx.Transition] = []
    var segment = Tx.Segment(build: old, start: start)
    var launch = UUID()
    var releases = UpdateAssessment.History(installedSequence: 1, highWater: 1, lastObserved: start)
    var origin = UpdateJournal.Origin.bootstrap(history: releases, launchID: launch)
    var verifiedSwaps: [Tx.Step] = []
    let tomorrow = now.addingTimeInterval(86_400)

    for rollback in [true, false] {
        let target: UInt64 = rollback ? 2 : 3
        let time = now.addingTimeInterval(rollback ? 0 : 12)
        let payload = UpdateAssessment.Review(
            channel: gate.channel,
            installed: old,
            candidate: new,
            installedSequence: releases.installedSequence,
            candidateSequence: target,
            issuedAt: Int64(start.timeIntervalSince1970),
            expiresAt: Int64(tomorrow.timeIntervalSince1970)
        )
        let review = try UpdateAssessment.SignedReview(
            payload: payload,
            signature: signer.signature(for: payload.signingBytes())
        )
        func coordinator(at date: Date) -> UpdateCoordinator {
            UpdateCoordinator(
                directory: folder,
                key: key,
                assessment: gate,
                now: { date },
                observe: { [launch] in
                    let current = try gate.identity.verify(bundle: installed, approved: old)
                    return .init(
                        benchmark: check.benchmark,
                        paused: false,
                        safety: .safe,
                        schema: current.schema,
                        runtime: .running(build: current, launchID: launch)
                    )
                }
            )
        }
        func prepare(
            _ trigger: UpdateCadence.Trigger,
            at date: Date
        ) throws -> UpdateCoordinator.Result {
            try coordinator(at: date).prepare(
                trigger,
                from: origin,
                installed: installed,
                candidate: alternate,
                review: review,
                segment: segment
            )
        }
        if rollback {
            guard case .checked(let early) = try prepare(.daily, at: now.addingTimeInterval(-1)),
                early.report?.decision == .baseline, early.nextDaily == now,
                try journal.current() == nil
            else { throw InspectionFailure.unexpectedDecision }
        }
        let prepared = try prepare(rollback ? .daily : .manual, at: time)
        guard case .reserved(let token, let result) = prepared,
            result.report?.decision == .eligible(sequence: target), result.nextDaily == tomorrow,
            case .pending(let pending) = try prepare(.daily, at: time), pending == token
        else { throw InspectionFailure.unexpectedDecision }
        let waiting = try UpdateCadence(
            assessment: gate,
            history: cadence,
            now: { time },
            evidence: { throw InspectionFailure.unexpectedDecision }
        ).check(.daily)
        guard waiting.report == nil, waiting.nextDaily == tomorrow
        else { throw InspectionFailure.unexpectedDecision }

        func observation(_ seconds: TimeInterval, _ running: UUID?) throws -> Tx.Observation {
            let build = try gate.identity.inspect(bundle: installed)
            return Tx.Observation(
                time: time.addingTimeInterval(seconds),
                safety: .safe,
                verifiedInstalled: build,
                verifiedAlternate: try gate.identity.inspect(bundle: alternate),
                schema: old.schema,
                runtime: running.map { .running(build: build, launchID: $0) } ?? .stopped
            )
        }
        guard let stop = try journal.current(), stop.id == token, stop.transaction.step == .stop,
            stop.transaction.originalLaunch == launch, stop.transaction.previous == segment,
            stop.transaction.candidate == new, stop.completed == expected
        else { throw InspectionFailure.exchangeTrial }
        let confirmed = try coordinator(at: time).verifyBeforeStop(
            expected: token,
            installed: installed,
            candidate: alternate
        )
        guard confirmed.id != token, confirmed.check.installed == old,
            confirmed.check.candidate == new, confirmed.check.approval == check.approval,
            confirmed.check.benchmark == check.benchmark,
            let fresh = try journal.current(), fresh.id == confirmed.id,
            fresh.transaction.step == .stop, fresh.transaction.originalLaunch == launch,
            fresh.transaction.previous == segment, fresh.transaction.candidate == new,
            fresh.transaction.lastObservation == time, fresh.completed == expected,
            fresh.sequence == stop.sequence,
            fresh.sequence?.authorizesForwardProgress(at: time) == true
        else { throw InspectionFailure.exchangeTrial }
        var id = confirmed.id
        func advance(
            _ step: Tx.Step,
            _ seconds: TimeInterval,
            running: UUID? = nil,
            healthy: Bool? = nil
        ) throws {
            guard let saved = try journal.current(), saved.id == id, saved.transaction.step == step,
                saved.completed == expected, saved.sequence?.highWater == target
            else { throw InspectionFailure.exchangeTrial }
            if step == .exchange || step == .restore {
                let upgrading = step == .exchange
                _ = try gate.identity.verify(bundle: installed, approved: upgrading ? old : new)
                _ = try gate.identity.verify(bundle: alternate, approved: upgrading ? new : old)
                let date = time.addingTimeInterval(seconds)
                guard !upgrading || saved.sequence?.authorizesForwardProgress(at: date) == true,
                    renameatx_np(fd, "Current.app", fd, "Alternate.app", UInt32(RENAME_SWAP)) == 0
                else { throw InspectionFailure.exchangeTrial }
            }
            let observed = try observation(seconds, running)
            var health: Tx.Health?
            if let running, let healthy {
                health = .init(
                    launchID: running,
                    firstCapture: observed.time.addingTimeInterval(-1),
                    searchPassed: healthy,
                    mcpPassed: true
                )
            }
            let next = try journal.reconcile(
                expected: id,
                check: confirmed.check,
                observation: observed,
                paused: false,
                stoppedAtLastCapture: step == .stop ? time : nil,
                health: health,
                rollbackSafe: rollback
            )
            guard next.transaction.step != .needsAttention, try Data(contentsOf: marker) == history
            else { throw InspectionFailure.exchangeTrial }
            if step == .exchange || step == .restore { verifiedSwaps.append(step) }
            id = next.id
        }
        try advance(.stop, 1)
        try advance(.exchange, 2)
        launch = UUID()
        try advance(.launch, 3, running: launch)
        try advance(.verify, 5, running: launch, healthy: !rollback)
        if rollback {
            try advance(.stopForRollback, 6)
            try advance(.restore, 7)
            launch = UUID()
            try advance(.relaunch, 8, running: launch)
            try advance(.verifyRecovery, 10, running: launch, healthy: true)
        }
        let change = Tx.Transition(
            previous: segment,
            candidate: new,
            lastCapture: time,
            next: .init(
                build: rollback ? old : new,
                start: time.addingTimeInterval(rollback ? 9 : 4)
            )
        )
        expected.append(change)
        guard let final = try journal.current(), final.id == id, final.completed == expected,
            final.transaction.step == (rollback ? Tx.Step.rolledBack(change) : .updated(change)),
            let sequence = final.sequence, sequence.installed == (rollback ? 1 : 3),
            sequence.highWater == target
        else { throw InspectionFailure.exchangeTrial }
        segment = change.next
        origin = .continuing(expected: final.id)
        releases = .init(
            installedSequence: sequence.installed,
            highWater: sequence.highWater,
            lastObserved: final.transaction.lastObservation
        )
    }
    let daily = try cadence.withExclusiveAccess { state, _ in state?.daily }
    guard daily == .checked(now), verifiedSwaps == [.exchange, .restore, .exchange],
        let saved = try journal.current(), saved.completed == expected,
        let first = saved.completed.first, let last = saved.completed.last,
        try Data(contentsOf: marker) == history
    else { throw InspectionFailure.exchangeTrial }
    return ExchangeEvidence(
        syntheticHealth: true,
        firstDayDeferred: true,
        dailyDeadlinePreserved: true,
        dailyRollbackRevision: first.next.build.revision,
        manualUpdateRevision: last.next.build.revision,
        atomicExchanges: verifiedSwaps.count,
        retainedTransitions: saved.completed.count,
        syntheticGapSeconds: saved.completed.map(\.captureGap),
        dailyIntervalSeconds: tomorrow.timeIntervalSince(now),
        benchmarkMarkerPreserved: true
    )
}

private func withSignedCopies<Result>(
    _ directory: URL,
    verifier: UpdateIdentity,
    old: UpdateBuild,
    new: UpdateBuild,
    run: (URL) throws -> Result
) throws -> Result {
    let installed = directory.appendingPathComponent("Installed.app", isDirectory: true)
    let candidate = directory.appendingPathComponent("Candidate.app", isDirectory: true)
    let folder = directory.deletingLastPathComponent().appendingPathComponent(
        "exchange-" + UUID().uuidString,
        isDirectory: true
    )
    guard mkdir(folder.path, 0o700) == 0 else { throw InspectionFailure.staging }
    let trial: Result
    do {
        try FileManager.default.copyItem(
            at: installed,
            to: folder.appendingPathComponent("Current.app")
        )
        try FileManager.default.copyItem(
            at: candidate,
            to: folder.appendingPathComponent("Alternate.app")
        )
        trial = try run(folder)
        _ = try verifier.verify(bundle: installed, approved: old)
        _ = try verifier.verify(bundle: candidate, approved: new)
    } catch {
        try FileManager.default.removeItem(at: folder)
        throw error
    }
    try FileManager.default.removeItem(at: folder)
    return trial
}

private func inspectStagedPair(_ directory: URL) throws {
    let installed = directory.appendingPathComponent("Installed.app", isDirectory: true)
    let candidate = directory.appendingPathComponent("Candidate.app", isDirectory: true)
    let verifier = UpdateIdentity()
    let old = try verifier.inspect(bundle: installed)
    let new = try verifier.inspect(bundle: candidate)
    guard old.revision != new.revision else { throw InspectionFailure.unchangedRevision }
    let check = UpdateCheck(installed: old, candidate: new, approval: nil, benchmark: .inactive)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let manual = check.decision(at: now, trigger: .manual)
    let daily = check.decision(at: now, trigger: .daily(lastCheck: nil))
    guard manual == .unreviewed, daily == .unreviewed else {
        throw InspectionFailure.unexpectedDecision
    }
    let observed = UpdateCheck.Approval(installed: old, candidate: new)
    let compatible: Bool
    do {
        try verifier.verifyUpgrade(installed: installed, candidate: candidate, approval: observed)
        compatible = true
    } catch UpdateIdentity.Failure.identityMismatch {
        compatible = false
    }
    try checkSignatureControls(directory, candidate: candidate)
    let report = Inspection(
        installedRevision: old.revision,
        candidateRevision: new.revision,
        installedSchema: old.schema,
        candidateSchema: new.schema,
        sameTeam: old.team == new.team,
        samePermissions: old.permissionIdentity == new.permissionIdentity,
        compatibleIncludingFeatures: compatible,
        manual: String(describing: manual),
        daily: String(describing: daily),
        rejectedMissingSealAndTamperedCLI: true
    )
    let data = try JSONEncoder().encode(report)
    print("STAGED_UPDATE_V1 " + String(decoding: data, as: UTF8.self))
    guard compatible else { throw InspectionFailure.unexpectedDecision }
    let review = try inspectFixtureReview(
        installed: installed,
        candidate: candidate,
        old: old,
        new: new,
        now: now,
        temporaryRoot: directory.deletingLastPathComponent()
    )
    let evidence = try JSONEncoder().encode(review)
    print("STAGED_UPDATE_V2 " + String(decoding: evidence, as: UTF8.self))

    let trial = try withSignedCopies(directory, verifier: verifier, old: old, new: new) { folder in
        try trialOnCopies(folder: folder, old: old, new: new, now: now)
    }
    let exchanged = try JSONEncoder().encode(trial)
    print("STAGED_UPDATE_V3 " + String(decoding: exchanged, as: UTF8.self))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_UPDATE_INSPECTION"] != nil))
func inspectSignedUpdateFixtures() {
    do {
        let token = ProcessInfo.processInfo.environment["RECALL_UPDATE_INSPECTION"] ?? ""
        try inspectStagedPair(stagingDirectory(token))
    } catch let failure as InspectionFailure {
        Issue.record("Staged inspection failed: \(failure)")
    } catch let failure as UpdateIdentity.Failure {
        Issue.record("Bundle verification failed: \(failure)")
    } catch {
        Issue.record("Could not inspect disposable fixtures")
    }
}

@Test func stagedInspectionRejectsPathsAsTokens() {
    for token in ["", ".", "../Candidate.app", "Candidate.app", UUID().uuidString + "/.."] {
        #expect(throws: InspectionFailure.staging) { try stagingDirectory(token) }
    }
}

#if DEBUG
    private func mark(_ app: StagedApp, revision: String) throws -> StagedApp {
        var fixture = app
        fixture.info["RecallRevision"] = nil
        fixture.info["RecallSchemaVersion"] = nil
        fixture.info["RecallVerificationOnly"] = true
        fixture.info["RecallVerificationRevision"] = String(repeating: revision, count: 40)
        try fixture.save()
        return fixture
    }

    @Test func verificationPairRejectsMixedOrAmbiguousStamps() throws {
        let identity = UpdateIdentity.verificationFixtures(check: signed)
        let ordinary = UpdateIdentity(check: signed)
        try staged { app in
            let release = try ordinary.inspect(bundle: app.root)
            #expect(throws: UpdateIdentity.Failure.invalidBundle) {
                try identity.inspect(bundle: app.root)
            }
            try staged { other in
                let fixture = try mark(other, revision: "b")
                let build = try identity.inspect(bundle: fixture.root)
                #expect(build.schema == Schema.latestVersion)
                #expect(throws: UpdateIdentity.Failure.invalidBundle) {
                    try ordinary.inspect(bundle: fixture.root)
                }
                #expect(throws: UpdateIdentity.Failure.invalidBundle) {
                    try identity.verifyUpgrade(
                        installed: app.root,
                        candidate: fixture.root,
                        approval: .init(installed: release, candidate: build)
                    )
                }
                for (key, value) in [
                    ("RecallRevision", release.revision),
                    ("RecallSchemaVersion", Schema.latestVersion),
                    ("RecallGoogleClientID", ""), ("RecallGoogleClientSecret", ""),
                    ("RecallVerificationOnly", false), ("RecallVerificationOnly", 1),
                    ("RecallVerificationOnly", "true"), ("RecallVerificationOnly", nil),
                    ("RecallVerificationRevision", nil),
                    ("RecallVerificationRevision", build.revision + "\n"),
                    ("RecallVerificationRevision", build.revision.uppercased()),
                ] as [(String, Any?)] {
                    var invalid = fixture
                    invalid.info[key] = value
                    try invalid.save()
                    #expect(throws: UpdateIdentity.Failure.invalidBundle) {
                        try identity.inspect(bundle: invalid.root)
                    }
                }
            }
        }
    }

    @Test func verificationPairRetainsSignatureDigestAndReviewChecks() throws {
        try staged { first in
            try staged { second in
                let installed = try mark(first, revision: "a")
                let candidate = try mark(second, revision: "b")
                let identity = UpdateIdentity.verificationFixtures(check: signed)
                let old = try identity.inspect(bundle: installed.root)
                let new = try identity.inspect(bundle: candidate.root)
                let report = try inspectFixtureReview(
                    installed: installed.root,
                    candidate: candidate.root,
                    old: old,
                    new: new,
                    now: Date(timeIntervalSince1970: 1_800_000_000),
                    temporaryRoot: installed.root.deletingLastPathComponent(),
                    identity: identity
                )
                #expect(report.reservedSequence == 2 && report.decisions["replay"] == "replay")
                for leaf in ["Fixture.app", "recall", "SQLCipher.framework"] {
                    let rejected = UpdateIdentity.verificationFixtures(check: { url in
                        if url.lastPathComponent == leaf {
                            throw UpdateIdentity.Failure.invalidSignature
                        }
                        return signed(url)
                    })
                    #expect(throws: UpdateIdentity.Failure.invalidSignature) {
                        try rejected.inspect(bundle: candidate.root)
                    }
                }
                #expect(throws: UpdateIdentity.Failure.identityMismatch) {
                    try identity.verifyUpgrade(
                        installed: installed.root,
                        candidate: candidate.root,
                        approval: .init(installed: old, candidate: new)
                    ) {
                        try candidate.write(Data([1]), "Resources/changed")
                    }
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_VERIFICATION_PAIR"] != nil))
    func superviseSignedVerificationPair() throws {
        let token = ProcessInfo.processInfo.environment["RECALL_VERIFICATION_PAIR"] ?? ""
        let directory = try stagingDirectory(token)
        let identity = UpdateIdentity.verificationFixtures()
        let old = try identity.inspect(bundle: directory.appendingPathComponent("Installed.app"))
        let new = try identity.inspect(bundle: directory.appendingPathComponent("Candidate.app"))
        try #require(old.revision != new.revision)
        try withSignedCopies(directory, verifier: identity, old: old, new: new) { folder in
            try SignedPairSupervisor(folder: folder, old: old, new: new).run()
        }
    }

    private struct VerificationPairEvidence: Encodable {
        let installedRevision: String
        let candidateRevision: String
        let testBinarySchema: Int
        let syntheticReview: ReviewInspection
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RECALL_VERIFICATION_PAIR"] != nil))
    func inspectSignedVerificationPair() {
        do {
            let token = ProcessInfo.processInfo.environment["RECALL_VERIFICATION_PAIR"] ?? ""
            let directory = try stagingDirectory(token)
            let installed = directory.appendingPathComponent("Installed.app", isDirectory: true)
            let candidate = directory.appendingPathComponent("Candidate.app", isDirectory: true)
            let identity = UpdateIdentity.verificationFixtures()
            let old = try identity.inspect(bundle: installed)
            let new = try identity.inspect(bundle: candidate)
            guard old.revision != new.revision else { throw InspectionFailure.unchangedRevision }
            let review = try inspectFixtureReview(
                installed: installed,
                candidate: candidate,
                old: old,
                new: new,
                now: Date(timeIntervalSince1970: 1_800_000_000),
                temporaryRoot: directory.deletingLastPathComponent(),
                identity: identity
            )
            let evidence = VerificationPairEvidence(
                installedRevision: old.revision,
                candidateRevision: new.revision,
                testBinarySchema: old.schema,
                syntheticReview: review
            )
            let data = try JSONEncoder().encode(evidence)
            print("VERIFICATION_PAIR_V1 " + String(decoding: data, as: UTF8.self))
        } catch let failure as UpdateIdentity.Failure {
            Issue.record("Verification pair rejected: \(failure)")
        } catch {
            Issue.record("Could not verify the disposable pair")
        }
    }
#endif
