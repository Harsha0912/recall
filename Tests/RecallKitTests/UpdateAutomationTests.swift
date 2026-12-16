import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private typealias Runtime = UpdateTransaction.Runtime
private typealias Report = UpdateAutomationReport

private struct LostAcknowledgement: Error {}

private final class Recorder {
    var time = start
    var runtime: Runtime
    var paused = false
    var safety = UpdateTransaction.Safety.safe
    var idle = true
    var idleBudget: Int?
    var writesIdle = true
    var stopDelay: TimeInterval = 1
    var refuse: UpdateBuild?
    var unacknowledged: UpdateBuild?
    var launchDelay: TimeInterval = 1
    var silent: UpdateBuild?
    var stops: [UUID] = []
    var launches: [UUID] = []
    var lastCapture = start
    var stoppedLaunch: UUID
    var firstCaptures: [UUID: Date] = [:]
    var hold: (() -> Void)?
    var onStop: (() -> Void)?
    private var stopAt: Date?
    private var pending: (build: UpdateBuild, id: UUID, at: Date)?
    let installed: URL
    let identity: UpdateIdentity

    init(build: UpdateBuild, launch: UUID, installed: URL, identity: UpdateIdentity) {
        runtime = .running(build: build, launchID: launch)
        stoppedLaunch = launch
        self.installed = installed
        self.identity = identity
    }

    func pause(_ seconds: TimeInterval) {
        time.addTimeInterval(seconds)
        if let stopAt, time >= stopAt {
            runtime = .stopped
            self.stopAt = nil
        }
        if let pending, time >= pending.at {
            runtime = .running(build: pending.build, launchID: pending.id)
            if pending.build != silent {
                firstCaptures[pending.id] = pending.at.addingTimeInterval(0.25)
            }
            self.pending = nil
        }
    }

    func isIdle() -> Bool {
        guard let budget = idleBudget else { return idle }
        idleBudget = budget - 1
        return budget > 0
    }

    func status() -> UpdateCoordinator.Status {
        .init(benchmark: .inactive, paused: paused, safety: safety, schema: 7, runtime: runtime)
    }

    func control(enabled: Bool) -> UpdateRecorder {
        guard enabled else { return .disabled(runtime: { self.runtime }, now: { self.time }) }
        return UpdateRecorder(
            signalStop: { id in
                guard case .running(_, let running) = self.runtime, running == id else {
                    throw UpdateJournal.Failure.ineligible
                }
                self.stops.append(id)
                self.lastCapture = self.time
                self.stoppedLaunch = id
                self.onStop?()
                if self.stopDelay.isFinite {
                    self.stopAt = self.time.addingTimeInterval(self.stopDelay)
                }
            },
            start: { build, id in
                guard try self.identity.inspect(bundle: self.installed) == build,
                    build != self.refuse
                else { throw UpdateTransaction.LaunchFailure.notStarted }
                self.launches.append(id)
                self.pending = (build, id, self.time.addingTimeInterval(self.launchDelay))
                if build == self.unacknowledged { throw LostAcknowledgement() }
            },
            runtime: { self.runtime },
            stoppedSource: { (self.stoppedLaunch, self.lastCapture) },
            probe: { id in
                let capture = self.firstCaptures[id].flatMap { $0 <= self.time ? $0 : nil }
                return .init(firstCapture: capture, searchPassed: true, mcpPassed: true)
            },
            now: { self.time },
            pause: pause
        )
    }
}

private struct Rig {
    let workspace: URL
    let installed: URL
    let old: UpdateBuild
    let new: UpdateBuild
    let recorder: Recorder
    let activation: UpdateActivation
    let identity: UpdateIdentity
    let make: (UpdateRecorder) -> UpdateAutomation

    func approve(_ trigger: UpdateActivation.Trigger = .manual) throws {
        let offer = try #require(try activation.current(at: recorder.time))
        _ = try activation.request(trigger, expected: offer.id, at: recorder.time)
    }

    var current: UpdateBuild {
        get throws { try identity.inspect(bundle: installed) }
    }
}

private func rig(_ body: (Rig) throws -> Void) throws {
    try staged { oldFixture in
        try staged { newFixture in
            let signer = Curve25519.Signing.PrivateKey()
            for (fixture, revision, sequence) in [(oldFixture, "a", "4"), (newFixture, "b", "6")] {
                var app = fixture
                app.info["RecallRevision"] = String(repeating: revision, count: 40)
                app.info["RecallUpdateChannel"] = "stable"
                app.info["RecallUpdateReviewKey"] =
                    signer.publicKey.rawRepresentation.base64EncodedString()
                app.info["RecallUpdateSequence"] = sequence
                try app.save()
            }
            let workspace = oldFixture.root.deletingLastPathComponent()
                .appendingPathComponent("workspace", isDirectory: true)
            try #require(mkdir(workspace.path, 0o700) == 0)
            let installed = workspace.appendingPathComponent("Current.app", isDirectory: true)
            try FileManager.default.copyItem(at: oldFixture.root, to: installed)
            let identity = UpdateIdentity(check: signed)
            let gate = UpdateAssessment(
                channel: "stable",
                publicKey: signer.publicKey,
                identity: identity
            )
            let key = SymmetricKey(size: .bits256)
            try UpdateCadenceHistory(directory: workspace, key: key, assessment: gate)
                .bootstrap(at: start)
            let old = try identity.inspect(bundle: installed)
            let new = try identity.inspect(bundle: newFixture.root)
            let recorder = Recorder(
                build: old,
                launch: UUID(),
                installed: installed,
                identity: identity
            )
            let producer = UpdateProducer(assessment: gate, now: { recorder.time })
            let payload = try producer.proposal(
                installed: installed,
                candidate: newFixture.root,
                installedSequence: 4,
                candidateSequence: 6,
                issuedAt: Int64(start.timeIntervalSince1970) - 10,
                expiresAt: Int64(start.timeIntervalSince1970) + 3600
            )
            try producer.stage(
                installed: installed,
                candidate: newFixture.root,
                review: .init(
                    payload: payload,
                    signature: try signer.signature(for: payload.signingBytes())
                ),
                in: workspace
            )
            let activation = UpdateActivation(
                directory: workspace,
                key: SymmetricKey(size: .bits256),
                installed: old.revision
            )
            try body(
                Rig(
                    workspace: workspace,
                    installed: installed,
                    old: old,
                    new: new,
                    recorder: recorder,
                    activation: activation,
                    identity: identity
                ) { control in
                    UpdateAutomation(
                        directory: workspace,
                        key: key,
                        assessment: gate,
                        activation: activation,
                        host: .init(
                            now: { recorder.time },
                            observe: { recorder.status() },
                            segmentStart: { start.addingTimeInterval(-86_400) },
                            idle: { recorder.isIdle() },
                            readiness: { _, _ in
                                recorder.hold?()
                                recorder.hold = nil
                                return .init(
                                    authorized: true,
                                    writesIdle: recorder.writesIdle,
                                    exclusionsReady: true,
                                    fallbackReady: true
                                )
                            },
                            recorder: control
                        )
                    )
                }
            )
        }
    }
}

@Suite
struct UpdateAutomationTests {
    @Test func offersThenSwitchesOnlyAfterFreshApprovalAndPublishesRedactedStatus() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            let offered = automation.tick()
            #expect(offered.phase == .offered)
            #expect(offered.running == String(rig.old.revision.prefix(12)))
            #expect(offered.verified == String(rig.new.revision.prefix(12)))
            #expect(offered.sequence == 6)
            #expect(automation.tick().phase == .offered)
            #expect(rig.recorder.stops.isEmpty)
            try rig.approve()
            let updated = automation.tick()
            #expect(updated.phase == .updated)
            #expect(updated.running == String(rig.new.revision.prefix(12)))
            #expect(updated.verified == updated.running)
            #expect(try rig.current == rig.new)
            #expect(rig.recorder.stops.count == 1 && rig.recorder.launches.count == 1)
            let gap = try #require(updated.recovery)
            #expect(!gap.restored && gap.captureGapSeconds > 0 && gap.captureGapSeconds < 5)
            #expect(try Report.read(in: rig.workspace) == updated)
            let json = try String(
                contentsOf: rig.workspace.appendingPathComponent(Report.fileName),
                encoding: .utf8
            )
            #expect(!json.contains(rig.workspace.path) && !json.contains(rig.old.digest))
            #expect(automation.tick().phase == .updated)
            #expect(rig.recorder.stops.count == 1)
        }
    }

    @Test(arguments: ["call", "paused", "unsafeCapture", "busy", "notIdle"])
    func defersWithoutStoppingUntilCaptureIsSafe(_ reason: String) throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            #expect(automation.tick().phase == .offered)
            let recorder = rig.recorder
            recorder.hold = {
                switch reason {
                case "call": recorder.safety = .call
                case "paused": recorder.paused = true
                case "unsafeCapture": recorder.safety = .unsafeCapture
                case "busy": recorder.writesIdle = false
                default: break
                }
            }
            if reason == "notIdle" { recorder.idleBudget = 1 }
            try rig.approve(reason == "notIdle" ? .daily : .manual)
            let held = automation.tick()
            #expect(held.phase == .waiting && held.wait?.rawValue == reason)
            #expect(recorder.stops.isEmpty)
            #expect(try rig.current == rig.old)
            #expect(try Report.read(in: rig.workspace) == held)
            recorder.safety = .safe
            recorder.paused = false
            recorder.writesIdle = true
            recorder.idleBudget = nil
            recorder.time.addTimeInterval(1)
            #expect(automation.tick().phase == .updated)
            #expect(try rig.current == rig.new)
        }
    }

    @Test func callAtApprovalNeedsAFreshApproval() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            #expect(automation.tick().phase == .offered)
            let first = try #require(try rig.activation.current(at: rig.recorder.time))
            try rig.approve()
            rig.recorder.safety = .call
            let held = automation.tick()
            #expect(held.phase == .waiting && held.wait == .call)
            rig.recorder.safety = .safe
            rig.recorder.time.addTimeInterval(1)
            #expect(automation.tick().phase == .offered)
            let renewed = try #require(try rig.activation.current(at: rig.recorder.time))
            #expect(renewed.id != first.id && !renewed.requested)
            #expect(automation.tick().phase == .offered && rig.recorder.stops.isEmpty)
            try rig.approve()
            #expect(automation.tick().phase == .updated)
        }
    }

    @Test func productionRecorderStaysDisabled() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: false))
            #expect(automation.tick().phase == .offered)
            try rig.approve()
            let held = automation.tick()
            #expect(held.phase == .waiting && held.wait == .notAuthorized)
            #expect(rig.recorder.stops.isEmpty)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func expiredApprovalCancelsBeforeStopAndKeepsSequenceConsumed() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            _ = automation.tick()
            rig.recorder.hold = { rig.recorder.safety = .call }
            try rig.approve()
            #expect(automation.tick().wait == .call)
            rig.recorder.time.addTimeInterval(301)
            #expect(automation.tick().phase == .cancelled)
            rig.recorder.safety = .safe
            #expect(automation.tick().phase == .cancelled)
            #expect(rig.recorder.stops.isEmpty)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func stopThatNeverCompletesNeedsAttentionAndIsNotRepeated() throws {
        try rig { rig in
            rig.recorder.stopDelay = .infinity
            let automation = rig.make(rig.recorder.control(enabled: true))
            _ = automation.tick()
            try rig.approve()
            let begun = rig.recorder.time
            #expect(automation.tick().phase == .attention)
            #expect(rig.recorder.time.timeIntervalSince(begun) <= 31)
            #expect(automation.tick().phase == .attention)
            #expect(rig.recorder.stops.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test(arguments: ["refused", "silent"])
    func failedCandidateRollsBackToTheOriginal(_ fault: String) throws {
        try rig { rig in
            if fault == "refused" {
                rig.recorder.refuse = rig.new
            } else {
                rig.recorder.silent = rig.new
            }
            let automation = rig.make(rig.recorder.control(enabled: true))
            _ = automation.tick()
            try rig.approve()
            let report = automation.tick()
            #expect(report.phase == .rolledBack)
            #expect(report.running == String(rig.old.revision.prefix(12)))
            #expect(try rig.current == rig.old)
            let recovery = try #require(report.recovery)
            #expect(recovery.restored && recovery.captureGapSeconds > 0)
            #expect(rig.recorder.launches.count == (fault == "refused" ? 1 : 2))
            #expect(rig.recorder.stops.count == rig.recorder.launches.count)
            #expect(automation.tick().phase == .rolledBack)
        }
    }

    @Test(arguments: ["lostAcknowledgement", "stillStarting", "recoveryLostAcknowledgement"])
    func uncertainLaunchNeedsAttentionWithoutASecondLaunch(_ fault: String) throws {
        try rig { rig in
            let recorder = rig.recorder
            switch fault {
            case "lostAcknowledgement": recorder.unacknowledged = rig.new
            case "stillStarting": recorder.launchDelay = 45
            default:
                recorder.refuse = rig.new
                recorder.unacknowledged = rig.old
            }
            let expected = fault == "recoveryLostAcknowledgement" ? rig.old : rig.new
            let automation = rig.make(recorder.control(enabled: true))
            _ = automation.tick()
            try rig.approve()
            #expect(automation.tick().phase == .attention)
            #expect(recorder.launches.count == 1 && recorder.stops.count == 1)
            #expect(try rig.current == expected)
            recorder.pause(60)
            #expect(automation.tick().phase == .attention)
            #expect(recorder.launches.count == 1 && recorder.stops.count == 1)
            #expect(try rig.current == expected)
        }
    }

    @Test func secondWorkerIsTurnedAwayWhileTheFirstHoldsTheWorkspace() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            let rival = rig.make(rig.recorder.control(enabled: true))
            _ = automation.tick()
            try rig.approve()
            var observed: Report?
            rig.recorder.onStop = { observed = rival.tick() }
            #expect(automation.tick().phase == .updated)
            #expect(observed?.phase == .waiting && observed?.wait == .busy)
            #expect(rig.recorder.stops.count == 1)
        }
    }

    @Test func tamperedCandidateIsUnverifiedAndNeverStopped() throws {
        try rig { rig in
            let automation = rig.make(rig.recorder.control(enabled: true))
            try Data([1]).write(
                to: rig.workspace.appendingPathComponent("pending-update/Alternate.app/Contents/x")
            )
            let report = automation.tick()
            #expect(report.phase == .unverified && report.verified == nil)
            #expect(try rig.activation.current(at: rig.recorder.time) == nil)
            #expect(rig.recorder.stops.isEmpty)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func enrolledAppRecordsAGatedReceipt() throws {
        try staged { fixture in
            var app = fixture
            app.info["CFBundleShortVersionString"] = RecallVersion.current
            app.info["CFBundleVersion"] = RecallVersion.current
            app.info["RecallSchemaVersion"] = Schema.latestVersion
            app.info["RecallUpdateChannel"] = "stable"
            app.info["RecallUpdateReviewKey"] =
                Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
            app.info["RecallUpdateSequence"] = "4"
            try app.save()
            let data = fixture.root.deletingLastPathComponent()
            let preview = try #require(
                StagedUpdatePreview(info: app.info, bundle: app.root, dataDirectory: data)
            )
            #expect(preview.inspectAndRecord() == .empty)
            let receipt = try Report.read(in: data)
            #expect(receipt.phase == .idle)
            #expect(receipt.running == String(repeating: "a", count: 12))
            #expect(
                receipt.blockers == [
                    .workspace, .activationSession, .recorderControl, .launchIdentity,
                    .healthProbe,
                ]
            )
            let verified = preview.receipt(
                .verified(
                    revision: String(repeating: "b", count: 40),
                    checkedAt: start,
                    expiresAt: start
                ),
                at: start
            )
            #expect(verified.phase == .waiting && verified.wait == .notAuthorized)
            #expect(verified.verified == String(repeating: "b", count: 12))
            let placed = try #require(
                StagedUpdatePreview(
                    info: app.info,
                    bundle: data.appendingPathComponent("Current.app"),
                    dataDirectory: data
                )
            )
            #expect(placed.receipt(.empty, at: start).blockers == UpdateAutomation.productionGaps)
        }
    }
}
