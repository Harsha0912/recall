import CryptoKit
import Darwin
import Foundation
import Testing

@testable import RecallKit

private enum InspectionFailure: Error {
    case staging, unchangedRevision, unexpectedDecision, signatureControl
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
    temporaryRoot: URL
) throws -> ReviewInspection {
    let signer = Curve25519.Signing.PrivateKey()
    let gate = UpdateAssessment(channel: "fixture", publicKey: signer.publicKey)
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
