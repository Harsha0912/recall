import CryptoKit
import Darwin
import Foundation
import Testing

@testable import RecallKit

private typealias Tx = UpdateTransaction

private func release(_ version: String, team: String = "team") -> UpdateBuild {
    UpdateBuild(
        version: version,
        revision: "revision-\(version)",
        digest: "digest-\(version)",
        bundleID: "fixture",
        team: team,
        permissionIdentity: "rights",
        schema: 1
    )
}

private func approved(_ old: UpdateBuild, _ new: UpdateBuild) -> UpdateCheck {
    UpdateCheck(
        installed: old,
        candidate: new,
        approval: .init(installed: old, candidate: new),
        benchmark: .inactive
    )
}

private let oldBuild = release("1")
private let newBuild = release("2")
private let pair = approved(oldBuild, newBuild)
private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(
    _ time: TimeInterval,
    installed: UpdateBuild = newBuild,
    alternate: UpdateBuild = oldBuild,
    launch: UUID? = nil
) -> Tx.Observation {
    .init(
        time: epoch.addingTimeInterval(time),
        safety: .safe,
        verifiedInstalled: installed,
        verifiedAlternate: alternate,
        schema: 1,
        runtime: launch.map { .running(build: installed, launchID: $0) } ?? .stopped
    )
}

private final class Fixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = SymmetricKey(size: .bits256)
    let launch = UUID()
    var journal: UpdateJournal { UpdateJournal(directory: directory, key: key) }

    init() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func begin() throws -> UpdateJournal.Checkpoint {
        try journal.begin(
            check: pair,
            trigger: .daily(lastCheck: nil),
            segment: .init(build: oldBuild, start: epoch),
            observation: snapshot(1, installed: oldBuild, alternate: newBuild, launch: UUID())
        )
    }

    func resume(
        _ step: Tx.Step,
        _ observation: Tx.Observation,
        health: Tx.Health? = nil,
        rollbackSafe: Bool = false
    ) throws -> UpdateJournal.Checkpoint {
        let saved = try #require(try journal.current())
        #expect(saved.transaction.step == step)
        return try journal.reconcile(
            expected: saved.id,
            check: pair,
            observation: observation,
            stoppedAtLastCapture: step == .stop ? epoch.addingTimeInterval(1) : nil,
            health: health,
            rollbackSafe: rollbackSafe
        )
    }

    func reachLaunch() throws {
        _ = try begin()
        _ = try resume(.stop, snapshot(2, installed: oldBuild, alternate: newBuild))
        _ = try resume(.exchange, snapshot(3))
    }

    func verify(search: Bool) throws -> UpdateJournal.Checkpoint {
        try reachLaunch()
        _ = try resume(.launch, snapshot(4, launch: launch))
        return try resume(
            .verify,
            snapshot(6, launch: launch),
            health: .init(
                launchID: launch,
                firstCapture: epoch.addingTimeInterval(5),
                searchPassed: search,
                mcpPassed: true
            ),
            rollbackSafe: true
        )
    }
}

@Suite
struct UpdateJournalTests {
    @Test func legacyCheckpointReopensAndContinuesWithoutMigration() throws {
        struct LegacyCheckpoint: Codable {
            let id: UUID
            let transaction: Tx
            let history: [Tx.Transition]
        }

        let fixture = try Fixture()
        let previous = Tx.Segment(build: oldBuild, start: epoch)
        let transaction = try #require(
            Tx(
                check: pair,
                trigger: .manual,
                segment: previous,
                observation: snapshot(
                    1,
                    installed: oldBuild,
                    alternate: newBuild,
                    launch: fixture.launch
                )
            )
        )
        let boundary = Tx.Transition(
            previous: .init(build: release("0"), start: epoch.addingTimeInterval(-10)),
            candidate: oldBuild,
            lastCapture: epoch.addingTimeInterval(-1),
            next: previous
        )
        let legacy = LegacyCheckpoint(id: UUID(), transaction: transaction, history: [boundary])
        let purpose = Data("recall-update-journal-v1".utf8)
        let box = try AES.GCM.seal(
            JSONEncoder().encode(legacy),
            using: fixture.key,
            authenticating: purpose
        )
        let bytes = try #require(box.combined)
        let file = fixture.directory.appendingPathComponent("updates.sealed")
        try #require(
            FileManager.default.createFile(
                atPath: file.path,
                contents: bytes,
                attributes: [.posixPermissions: 0o600]
            )
        )

        let reopened = try #require(try fixture.journal.current())
        #expect(reopened.id == legacy.id)
        #expect(reopened.completed == [boundary])
        #expect(try Data(contentsOf: file) == bytes)
        let advanced = try fixture.resume(
            .stop,
            snapshot(2, installed: oldBuild, alternate: newBuild)
        )
        let plaintext = try AES.GCM.open(
            AES.GCM.SealedBox(combined: Data(contentsOf: file)),
            using: fixture.key,
            authenticating: purpose
        )
        let fields = try #require(
            try JSONSerialization.jsonObject(with: plaintext) as? [String: Any]
        )
        #expect(Set(fields.keys) == ["id", "transaction", "history"])
        let decoded = try JSONDecoder().decode(LegacyCheckpoint.self, from: plaintext)
        #expect(decoded.id == advanced.id)
        #expect(decoded.id != legacy.id)
        #expect(decoded.transaction.step == .exchange)
        #expect(decoded.transaction.originalLaunch == fixture.launch)
        #expect(decoded.history == [boundary])
    }

    @Test(arguments: [true, false])
    func aSurvivingDescriptorDoesNotExtendTheLock(throwing: Bool) throws {
        let fixture = try Fixture()
        let path = fixture.directory.appendingPathComponent("updates.lock").path
        var duplicate: Int32 = -1
        defer { if duplicate >= 0 { close(duplicate) } }
        do {
            let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            try #require(fd >= 0)
            defer { close(fd) }
            try UpdateJournal.withExclusiveLock(on: fd) {
                duplicate = dup(fd)
                try #require(duplicate >= 0)
                #expect(throws: UpdateJournal.Failure.busy) { try fixture.journal.current() }
                if throwing { throw UpdateJournal.Failure.conflict }
            }
            #expect(!throwing)
        } catch UpdateJournal.Failure.conflict {
            #expect(throwing)
        }
        #expect(try fixture.journal.current() == nil)
    }

    @Test func aRestartKeepsOneBoundaryAndRequiresContinuityForTheNextVersion() throws {
        let fixture = try Fixture()
        let verified = try fixture.verify(search: true)
        let transition = try #require(verified.completed.first)
        #expect(verified.transaction.step == .updated(transition))
        #expect(transition.captureGap == 4)
        #expect(!transition.containsPreviousInterval(from: epoch, to: transition.next.start))
        let retry = try fixture.resume(.updated(transition), snapshot(7))
        #expect(retry.id == verified.id)
        #expect(retry.completed == [transition])
        let next = release("3")
        let observation = snapshot(8, installed: newBuild, alternate: next, launch: fixture.launch)
        #expect(throws: UpdateJournal.Failure.self) {
            try fixture.journal.begin(
                check: approved(newBuild, next),
                trigger: .manual,
                segment: .init(build: newBuild, start: epoch),
                observation: observation
            )
        }
        for invalid in [
            snapshot(8, installed: newBuild, alternate: next, launch: UUID()),
            snapshot(5, installed: newBuild, alternate: next, launch: fixture.launch),
        ] {
            #expect(throws: UpdateJournal.Failure.self) {
                try fixture.journal.begin(
                    check: approved(newBuild, next),
                    trigger: .manual,
                    segment: transition.next,
                    observation: invalid
                )
            }
        }
        let following = try fixture.journal.begin(
            check: approved(newBuild, next),
            trigger: .manual,
            segment: transition.next,
            observation: observation
        )
        #expect(following.completed == [transition])
        #expect(following.transaction.step == .stop)
    }

    @Test func rollbackSurvivesRestartAtEachStepButRequiresNewHealthEvidence() throws {
        let fixture = try Fixture()
        let failed = try fixture.verify(search: false)
        #expect(failed.completed.isEmpty)
        _ = try fixture.resume(.stopForRollback, snapshot(7), rollbackSafe: true)
        _ = try fixture.resume(.restore, snapshot(8, installed: oldBuild, alternate: newBuild))
        let id = UUID()
        let recovery = snapshot(9, installed: oldBuild, alternate: newBuild, launch: id)
        _ = try fixture.resume(.relaunch, recovery)
        let verified = try fixture.resume(
            .verifyRecovery,
            snapshot(11, installed: oldBuild, alternate: newBuild, launch: id),
            health: .init(
                launchID: id,
                firstCapture: epoch.addingTimeInterval(10),
                searchPassed: true,
                mcpPassed: true
            )
        )
        let change = try #require(verified.completed.first)
        #expect(verified.transaction.step == .rolledBack(change))
        #expect(change.previous.build == change.next.build)
        #expect(change.captureGap == 9)
        let third = release("3")
        _ = try fixture.journal.begin(
            check: approved(oldBuild, third),
            trigger: .manual,
            segment: change.next,
            observation: snapshot(12, installed: oldBuild, alternate: third, launch: id)
        )
        let reopened = try #require(try fixture.journal.current())
        #expect(reopened.completed.map { $0.candidate } == [newBuild])
        #expect(reopened.transaction.candidate == third)
    }

    @Test func aPendingStopCannotBeReissuedOrOverwritten() throws {
        let fixture = try Fixture()
        let first = try fixture.begin()
        #expect(throws: UpdateJournal.Failure.self) { try fixture.begin() }
        let stillRunning = snapshot(
            2,
            installed: oldBuild,
            alternate: newBuild,
            launch: first.transaction.originalLaunch
        )
        let blocked = try fixture.resume(.stop, stillRunning)
        #expect(blocked.transaction.step == .needsAttention)
        #expect(throws: UpdateJournal.Failure.self) {
            try fixture.journal.reconcile(
                expected: first.id,
                check: pair,
                observation: snapshot(3)
            )
        }
        #expect(throws: UpdateJournal.Failure.self) { try fixture.begin() }
        #expect(try fixture.journal.current()?.id == blocked.id)
    }

    @Test func anInterruptedLaunchCannotProveFailureOrAuthorizeReplacement() throws {
        for observed in [
            snapshot(4), snapshot(4, installed: release("3"), launch: UUID()),
            snapshot(4, alternate: release("1", team: "other"), launch: UUID()),
        ] {
            let fixture = try Fixture()
            try fixture.reachLaunch()
            let result = try fixture.resume(.launch, observed, rollbackSafe: true)
            #expect(result.transaction.step == .needsAttention)
            #expect(result.completed.isEmpty)
        }
    }

    @Test func unsignedJournalCannotAuthorizeRecoveryFromARejectedSpawn() throws {
        let fixture = try Fixture()
        try fixture.reachLaunch()
        let launch = try #require(try fixture.journal.current())
        #expect(throws: UpdateJournal.Failure.ineligible) {
            try fixture.journal.reconcile(
                expected: launch.id,
                check: pair,
                observation: snapshot(4),
                launchFailure: .notStarted,
                rollbackSafe: true
            )
        }
        #expect(try fixture.journal.current()?.id == launch.id)
    }

    @Test func aDifferentApprovalCannotResumeAnExchange() throws {
        let fixture = try Fixture()
        _ = try fixture.begin()
        let pending = try fixture.resume(
            .stop,
            snapshot(2, installed: oldBuild, alternate: newBuild)
        )
        #expect(throws: UpdateJournal.Failure.self) {
            try fixture.journal.reconcile(
                expected: pending.id,
                check: approved(oldBuild, release("3")),
                observation: snapshot(3)
            )
        }
        #expect(try fixture.journal.current()?.id == pending.id)
        let blocked = try fixture.resume(
            .exchange,
            snapshot(3, installed: oldBuild, alternate: newBuild)
        )
        #expect(blocked.transaction.step == .needsAttention)
    }

    @Test func aPendingRecordAloneIsInsufficientSpaceToBegin() throws {
        let fixture = try Fixture()
        let verified = try fixture.verify(search: true)
        let transition = try #require(verified.completed.first)
        let journal = UpdateJournal(
            directory: fixture.directory,
            key: fixture.key,
            maximumBytes: 8 * 1024
        )
        #expect(try journal.current()?.id == verified.id)
        let next = release("3")
        #expect(throws: UpdateJournal.Failure.self) {
            try journal.begin(
                check: approved(newBuild, next),
                trigger: .daily(lastCheck: nil),
                segment: transition.next,
                observation: snapshot(
                    8,
                    installed: newBuild,
                    alternate: next,
                    launch: fixture.launch
                )
            )
        }
        #expect(try fixture.journal.current()?.id == verified.id)
    }

    @Test func unreadableStateNeverPermitsANewTransaction() throws {
        let fixture = try Fixture()
        _ = try fixture.begin()
        let file = fixture.directory.appendingPathComponent("updates.sealed")
        let wrongKey = UpdateJournal(directory: fixture.directory, key: .init(size: .bits256))
        #expect(throws: UpdateJournal.Failure.self) { try wrongKey.current() }
        var corrupted = try Data(contentsOf: file)
        corrupted[0] ^= 1
        for bytes in [corrupted, Data(corrupted.prefix(12)), Data()] {
            try bytes.write(to: file)
            #expect(throws: UpdateJournal.Failure.self) { try fixture.journal.current() }
            #expect(throws: UpdateJournal.Failure.self) { try fixture.begin() }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
