import CryptoKit
import Darwin
import Foundation
import Testing

@testable import RecallKit

private struct TrialEvidence: Encodable {
    let trigger: String
    let installedVersion: String
    let installedRevision: String
    let candidateVersion: String
    let candidateRevision: String
    let previousStart: Date
    let protectedAt: Date
    let eligibleAt: Date
    let lastCapture: Date
    let gapSeconds: TimeInterval
    let nextStart: Date
    let nextVersion: String
    let nextRevision: String
    let searchPassed: Bool
    let rolledBack: Bool
}

@Test(arguments: [true, false], [true, false])
func updateTrialReopensAfterEachAction(manual: Bool, searchPassed: Bool) throws {
    typealias Tx = UpdateTransaction
    try staged { installed in
        let folder = installed.root.deletingLastPathComponent()
        var alternate = StagedApp(
            root: folder.appendingPathComponent("Alternate.app", isDirectory: true)
        )
        alternate.info["CFBundleShortVersionString"] = "3"
        alternate.info["CFBundleVersion"] = "3"
        alternate.info["RecallRevision"] = String(repeating: "b", count: 40)
        try alternate.assemble()
        let payload = "Resources/payload"
        let oldPayload = Data("original fixture".utf8)
        let newPayload = Data("candidate fixture".utf8)
        try installed.write(oldPayload, payload)
        try alternate.write(newPayload, payload)

        let verifier = UpdateIdentity(check: signed)
        let old = try verifier.inspect(bundle: installed.root)
        let new = try verifier.inspect(bundle: alternate.root)
        let approval = UpdateCheck.Approval(installed: old, candidate: new)
        try verifier.verifyUpgrade(
            installed: installed.root,
            candidate: alternate.root,
            approval: approval
        )

        let directory = folder.appendingPathComponent("state")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let sentinel = directory.appendingPathComponent("history")
        let history = Data("synthetic history".utf8)
        try history.write(to: sentinel)
        let key = SymmetricKey(size: .bits256)
        var journal: UpdateJournal { UpdateJournal(directory: directory, key: key) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let now = start.addingTimeInterval(86_400)
        let previous = Tx.Segment(build: old, start: start)
        let check = UpdateCheck(
            installed: old,
            candidate: new,
            approval: approval,
            benchmark: .active(since: start)
        )

        func observe(_ seconds: TimeInterval, launch: UUID?) throws -> Tx.Observation {
            let current = try verifier.inspect(bundle: installed.root)
            return Tx.Observation(
                time: now.addingTimeInterval(seconds),
                safety: .safe,
                verifiedInstalled: current,
                verifiedAlternate: try verifier.inspect(bundle: alternate.root),
                schema: old.schema,
                runtime: launch.map { .running(build: current, launchID: $0) } ?? .stopped
            )
        }

        func resume(
            _ step: Tx.Step,
            _ seconds: TimeInterval,
            launch: UUID? = nil,
            search: Bool? = nil
        ) throws {
            let saved = try #require(try journal.current())
            try #require(saved.transaction.step == step)
            #expect(saved.completed.isEmpty)
            if step == .exchange || step == .restore {
                try #require(
                    renamex_np(installed.root.path, alternate.root.path, UInt32(RENAME_SWAP)) == 0
                )
                let upgrading = step == .exchange
                #expect(try verifier.inspect(bundle: installed.root) == (upgrading ? new : old))
                #expect(try verifier.inspect(bundle: alternate.root) == (upgrading ? old : new))
                #expect(
                    try Data(contentsOf: installed.url(payload))
                        == (upgrading ? newPayload : oldPayload)
                )
                #expect(
                    try Data(contentsOf: alternate.url(payload))
                        == (upgrading ? oldPayload : newPayload)
                )
                #expect(try Data(contentsOf: sentinel) == history)
            }
            var health: Tx.Health?
            if let launch, let search {
                health = Tx.Health(
                    launchID: launch,
                    firstCapture: now.addingTimeInterval(seconds - 1),
                    searchPassed: search,
                    mcpPassed: true
                )
            }
            _ = try journal.reconcile(
                expected: saved.id,
                check: check,
                observation: observe(seconds, launch: launch),
                stoppedAtLastCapture: step == .stop ? now : nil,
                health: health,
                rollbackSafe: step == .verify || step == .stopForRollback
            )
        }

        let trigger: UpdateCheck.Trigger = manual ? .manual : .daily(lastCheck: start)
        let protectedAt = now.addingTimeInterval(-1)
        try #require(check.decision(at: protectedAt, trigger: trigger) == .baseline)
        try #require(check.decision(at: now, trigger: trigger) == .eligible)
        _ = try journal.begin(
            check: check,
            trigger: trigger,
            segment: previous,
            observation: observe(0, launch: UUID())
        )
        let attempt = UUID()
        try resume(.stop, 1)
        try resume(.exchange, 2)
        try resume(.launch, 3, launch: attempt)
        try resume(.verify, 5, launch: attempt, search: searchPassed)
        if !searchPassed {
            let recovery = UUID()
            try resume(.stopForRollback, 6)
            try resume(.restore, 7)
            try resume(.relaunch, 8, launch: recovery)
            try resume(.verifyRecovery, 10, launch: recovery, search: true)
        }

        let saved = try #require(try journal.current())
        let expected = Tx.Transition(
            previous: previous,
            candidate: new,
            lastCapture: now,
            next: .init(
                build: searchPassed ? new : old,
                start: now.addingTimeInterval(searchPassed ? 4 : 9)
            )
        )
        #expect(saved.completed == [expected])
        #expect(
            saved.transaction.step
                == (searchPassed ? Tx.Step.updated(expected) : Tx.Step.rolledBack(expected))
        )
        #expect(try verifier.inspect(bundle: installed.root) == expected.next.build)
        #expect(try Data(contentsOf: sentinel) == history)

        if ProcessInfo.processInfo.environment["RECALL_UPDATE_TRIAL"] == "generated-v1" {
            let change = try #require(saved.completed.first)
            let row = TrialEvidence(
                trigger: manual ? "manual" : "daily",
                installedVersion: change.previous.build.version,
                installedRevision: change.previous.build.revision,
                candidateVersion: change.candidate.version,
                candidateRevision: change.candidate.revision,
                previousStart: change.previous.start,
                protectedAt: protectedAt,
                eligibleAt: now,
                lastCapture: change.lastCapture,
                gapSeconds: change.captureGap,
                nextStart: change.next.start,
                nextVersion: change.next.build.version,
                nextRevision: change.next.build.revision,
                searchPassed: searchPassed,
                rolledBack: saved.transaction.step == .rolledBack(change)
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(row)
            print("UPDATE_TRIAL_V1 " + String(decoding: data, as: UTF8.self))
        }
    }
}
