import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private typealias Tx = UpdateTransaction

private func probeExecutable() throws -> URL {
    var image = Dl_info()
    try #require(dladdr(#dsohandle, &image) != 0)
    let path = try #require(image.dli_fname)
    var folder = URL(fileURLWithPath: String(cString: path))
    while folder.pathComponents.count > 1, folder.pathExtension != "xctest" {
        folder.deleteLastPathComponent()
    }
    try #require(folder.pathExtension == "xctest")
    let probe = folder.deletingLastPathComponent().appendingPathComponent("RecallUpdateProbe")
    try #require(FileManager.default.isExecutableFile(atPath: probe.path))
    return probe
}

private func withoutDebugSymbols(_ executable: URL, in root: URL) async throws -> URL {
    let copy = root.appendingPathComponent("RecallUpdateProbe")
    try FileManager.default.copyItem(at: executable, to: copy)
    for arguments in [["strip", "-S", "-x"], ["codesign", "--force", "--sign", "-"]] {
        let tool = try await runProcess(
            URL(fileURLWithPath: "/usr/bin/xcrun"),
            arguments + [copy.path]
        )
        try #require(tool.status == 0, "\(tool.output)")
    }
    return copy
}

private func withProbeDirectory(_ body: (URL) throws -> Void) throws {
    let root = try UpdateProbeFixture.root(id: UUID())
    try #require(mkdir(root.path, 0o700) == 0)
    defer {
        do { try FileManager.default.removeItem(at: root) } catch {
            Issue.record("Failed to remove the probe fixture")
        }
    }
    let history = root.appendingPathComponent("history", isDirectory: true)
    try #require(mkdir(history.path, 0o700) == 0)
    try body(root)
}

private final class Probe {
    struct Evidence: Decodable {
        let pid: Int32
        let inode: UInt64
        let revision: String
        let schema: Int
        let launch: UUID
        let direct: Int
        let mcp: Int
        let required: Int
    }

    let process = Process()
    private let input = Pipe()
    private let exited = DispatchGroup()
    let evidence: Evidence

    init(app: StagedApp, products: URL, base: Int, attempt: UUID) throws {
        let root = app.root.deletingLastPathComponent()
        let output = Pipe()
        process.currentDirectoryURL = root
        process.executableURL = app.url("MacOS/RecallApp")
        process.arguments = [String(base), attempt.uuidString]
        process.environment = [
            "HOME": root.path, "TMPDIR": root.path, "DYLD_FRAMEWORK_PATH": products.path,
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        exited.enter()
        process.terminationHandler = { [exited] _ in exited.leave() }
        do {
            try process.run()
        } catch {
            exited.leave()
            throw error
        }
        do {
            let reader = output.fileHandleForReading
            defer { try? reader.close() }
            let fd = reader.fileDescriptor
            try #require(fcntl(fd, F_SETFL, O_NONBLOCK) == 0)
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let deadline = DispatchTime.now() + .seconds(longestWait)
            while true {
                let now = DispatchTime.now()
                try #require(now < deadline)
                let remaining = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
                let ready = poll(&descriptor, 1, Int32(remaining))
                if ready < 0 && errno == EINTR { continue }
                try #require(ready == 1 && descriptor.revents & Int16(POLLIN) != 0)
                break
            }
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            try #require(count > 0)
            evidence = try JSONDecoder().decode(Evidence.self, from: Data(bytes.prefix(count)))
            try #require(process.isRunning && process.processIdentifier == evidence.pid)
        } catch {
            Self.reap(process, input, exited)
            if !process.isRunning {
                Issue.record("Probe exited early (status \(process.terminationStatus)).")
            }
            throw error
        }
    }

    private static func reap(_ process: Process, _ input: Pipe, _ exited: DispatchGroup) {
        try? input.fileHandleForWriting.close()
        if exited.wait(timeout: .now() + .seconds(longestWait)) == .success { return }
        Issue.record("Probe failed to exit after closing its input")
        let pid = process.processIdentifier
        for signal in [SIGTERM, SIGKILL] {
            if pid > 1 && process.isRunning { _ = kill(pid, signal) }
            if exited.wait(timeout: .now() + .seconds(longestWait)) == .success { return }
        }
        Issue.record("Probe termination was not confirmed")
    }

    func stop(finalBase: Int? = nil) throws {
        do {
            defer { Self.reap(process, input, exited) }
            if let finalBase {
                let writer = input.fileHandleForWriting
                try #require(fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
                let line = String(finalBase) + "\n"
                try writer.write(contentsOf: Data(line.utf8))
            }
        }
        try #require(!process.isRunning)
        try #require(process.terminationReason == .exit)
        try #require(process.terminationStatus == (evidence.required == 1 ? 0 : 1))
    }

    deinit {
        if process.isRunning { Self.reap(process, input, exited) }
    }
}

@Suite(.serialized) struct UpdateProcessHealthTests {
    @Test func updateProcessHealthPreservesHistoryAcrossRollback() async throws {
        try await runUpdateProbe(callBeforeStop: nil)
    }

    @Test func updateProcessHealthRejectsCallBeforeStop() async throws {
        try await runUpdateProbe(callBeforeStop: .manual)
        try await runUpdateProbe(callBeforeStop: .daily)
    }
}

private func runUpdateProbe(callBeforeStop: UpdateCadence.Trigger?) async throws {
    let tools = temporaryFolder()
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tools) }
    let built = try probeExecutable()
    let stripped = try await withoutDebugSymbols(built, in: tools)
    try withProbeDirectory { root in
        let executable = root.appendingPathComponent("RecallUpdateProbe")
        try FileManager.default.copyItem(at: stripped, to: executable)
        let installed = StagedApp(
            root: root.appendingPathComponent("Fixture.app", isDirectory: true)
        )
        try installed.assemble()
        let history = root.appendingPathComponent("history", isDirectory: true)
        let database = try UpdateProbeFixture.open(in: root, create: true)
        let schema = try database.schemaVersion()
        let key = SymmetricKey(size: .bits256)
        let verifier = UpdateIdentity(check: signed)
        let signer = Curve25519.Signing.PrivateKey()
        let gate = UpdateAssessment(
            channel: "probe",
            publicKey: signer.publicKey,
            identity: verifier
        )
        var journal: UpdateJournal { UpdateJournal(directory: history, key: key, assessment: gate) }
        let base = 1_800_000_000 - Int(DispatchTime.now().uptimeNanoseconds / 1_000_000_000)
        let start = UpdateProbeFixture.timestamp(base: base)
        try UpdateCadenceHistory(directory: history, key: key, assessment: gate).bootstrap(
            at: start
        )
        let seed = Moment(
            timestamp: start.addingTimeInterval(-1),
            appName: "Notebook",
            bundleID: "fixture.note",
            windowTitle: "Notes",
            text: "Marigold itinerary",
            source: .accessibility
        )
        try database.moments.insert(seed)

        var executables = [String: UInt64]()
        func stage(_ app: StagedApp, version: String, revision: String, mode: String) throws
            -> UpdateBuild
        {
            var fixture = app
            fixture.info["CFBundleShortVersionString"] = version
            fixture.info["CFBundleVersion"] = version
            fixture.info["RecallRevision"] = String(repeating: revision, count: 40)
            fixture.info["RecallSchemaVersion"] = schema
            fixture.info["ProbeSearchMode"] = mode
            try fixture.save()
            let target = fixture.url("MacOS/RecallApp")
            try FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: executable, to: target)
            let build = try verifier.inspect(bundle: fixture.root)
            var info = stat()
            try #require(lstat(target.path, &info) == 0)
            executables[build.revision] = info.st_ino
            return build
        }

        func latest(_ launch: UUID) throws -> Moment {
            let rows = try database.moments.newestMoments(since: start, limit: 1)
            let record = try #require(rows.first)
            try #require(record.id == launch)
            return record
        }

        var launches = [UUID]()
        func launch(_ build: UpdateBuild, base: Int, attempt: UUID = UUID()) throws -> Probe {
            let before = UpdateProbeFixture.timestamp(base: base)
            let child = try Probe(
                app: installed,
                products: built.deletingLastPathComponent(),
                base: base,
                attempt: attempt
            )
            let evidence = child.evidence
            try #require(evidence.launch == attempt)
            try #require(evidence.revision == build.revision && evidence.schema == build.schema)
            try #require(executables[build.revision] == evidence.inode)
            try #require(evidence.direct == 1 && evidence.mcp == 1)
            try #require(!launches.contains(evidence.launch))
            let capture = try latest(evidence.launch).timestamp
            try #require(capture >= before && capture <= UpdateProbeFixture.timestamp(base: base))
            launches.append(evidence.launch)
            return child
        }

        let original = try stage(installed, version: "2", revision: "a", mode: "keyword")
        var active: Probe? = try launch(original, base: base)
        defer { active = nil }
        try #require(active?.evidence.required == 1)
        let first = try #require(active?.evidence.launch)
        let baseline = try latest(first).timestamp
        var previous = Tx.Segment(build: original, start: baseline)
        var origin = UpdateJournal.Origin.bootstrap(
            history: .init(installedSequence: 2, highWater: 2, lastObserved: start),
            launchID: first
        )
        var completed = [Tx.Transition]()

        let triggers: [UpdateCadence.Trigger] = [.manual, .daily]
        for trigger in triggers {
            let rollback = trigger == .daily
            let version = rollback ? "4" : "3"
            let alternate = StagedApp(
                root: root.appendingPathComponent("Build" + version + ".app", isDirectory: true)
            )
            try alternate.assemble()
            let candidate = try stage(
                alternate,
                version: version,
                revision: rollback ? "c" : "b",
                mode: rollback ? "meaning" : "keyword"
            )
            let day = 86_400
            let shift = rollback ? 2 * day : day
            let due = baseline.addingTimeInterval(Double(shift))
            let legBase = base + shift
            let sequence: UInt64 = rollback ? 4 : 3
            let payload = UpdateAssessment.Review(
                channel: gate.channel,
                installed: previous.build,
                candidate: candidate,
                installedSequence: sequence - 1,
                candidateSequence: sequence,
                issuedAt: Int64(start.timeIntervalSince1970),
                expiresAt: Int64(due.timeIntervalSince1970) + Int64(day)
            )
            let review = try UpdateAssessment.SignedReview(
                payload: payload,
                signature: signer.signature(for: payload.signingBytes())
            )
            let benchmark = UpdateCheck.Benchmark.active(since: baseline)

            var safety = Tx.Safety.safe
            func observe() throws -> UpdateCoordinator.Status {
                var runtime = Tx.Runtime.stopped
                if let active {
                    let build = try verifier.inspect(bundle: installed.root)
                    try #require(
                        active.process.isRunning && active.evidence.revision == build.revision
                    )
                    runtime = .running(build: build, launchID: active.evidence.launch)
                }
                return .init(
                    benchmark: benchmark,
                    paused: false,
                    safety: safety,
                    schema: try database.schemaVersion(),
                    runtime: runtime
                )
            }

            func coordinator(now: @escaping () -> Date) -> UpdateCoordinator {
                UpdateCoordinator(
                    directory: history,
                    key: key,
                    assessment: gate,
                    now: now,
                    observe: observe
                )
            }

            func prepare(_ trigger: UpdateCadence.Trigger, at time: Date, current: Bool = false)
                throws -> UpdateCoordinator.Result
            {
                try coordinator(now: { time }).prepare(
                    trigger,
                    from: origin,
                    installed: installed.root,
                    candidate: current ? installed.root : alternate.root,
                    review: current ? nil : review,
                    segment: previous
                )
            }
            guard case .checked(let early) = try prepare(.daily, at: due.addingTimeInterval(-1)),
                early.report?.decision == (rollback ? nil : .baseline), early.nextDaily == due
            else { Issue.record("Expected a protected or not-yet-due check"); return }
            if !rollback {
                guard case .checked(let current) = try prepare(.daily, at: due, current: true),
                    current.report?.decision == .current,
                    current.nextDaily == due.addingTimeInterval(Double(day))
                else { Issue.record("Expected the first completed daily check"); return }
            }
            guard
                case .reserved(let token, let result) = try prepare(trigger, at: due),
                result.report?.decision == .eligible(sequence: sequence),
                result.nextDaily == due.addingTimeInterval(Double(day)),
                let stop = try journal.current(), stop.id == token, stop.transaction.step == .stop,
                stop.transaction.originalLaunch == active?.evidence.launch
            else { Issue.record("Expected a confirmed reservation for the running probe"); return }

            var swaps = 0
            var confirmation: UpdateCoordinator.ConfirmedStop?
            var finalCapture: Date?
            let liveCoordinator = coordinator(now: { UpdateProbeFixture.timestamp(base: legBase) })
            let host = UpdateHost(
                coordinator: liveCoordinator,
                installed: installed.root,
                candidate: alternate.root,
                exchange: {
                    try #require(
                        renamex_np(installed.root.path, alternate.root.path, UInt32(RENAME_SWAP))
                            == 0
                    )
                    swaps += 1
                },
                launch: { build, attempt in
                    active = try launch(build, base: legBase, attempt: attempt)
                },
                stopForRollback: { launchID in
                    let child = try #require(active)
                    try #require(child.evidence.launch == launchID)
                    try child.stop()
                    active = nil
                },
                health: { launchID in
                    let evidence = try #require(active?.evidence)
                    try #require(evidence.launch == launchID)
                    let failedCandidate = rollback && evidence.revision == candidate.revision
                    try #require(evidence.required == (failedCandidate ? -1 : 1))
                    return Tx.Health(
                        launchID: evidence.launch,
                        firstCapture: try latest(evidence.launch).timestamp,
                        searchPassed: evidence.direct == 1,
                        mcpPassed: evidence.mcp == 1 && evidence.required == 1
                    )
                },
                rollbackSafe: { original in
                    try database.schemaVersion() == original.schema
                }
            )

            func stopAndExchange() throws -> UpdateJournal.Checkpoint {
                try #require(stop.completed == completed)
                let child = try #require(active)
                let confirmed = try liveCoordinator.verifyBeforeStop(
                    expected: token,
                    installed: installed.root,
                    candidate: alternate.root
                )
                confirmation = confirmed
                try #require(confirmed.id != token)
                try #require(
                    confirmed.check.installed == previous.build
                        && confirmed.check.candidate == candidate
                )
                let before = UpdateProbeFixture.timestamp(base: legBase)
                try child.stop(finalBase: legBase)
                active = nil
                let end = try #require(try latest(child.evidence.launch).updatedAt)
                try #require(end >= before && end <= UpdateProbeFixture.timestamp(base: legBase))
                finalCapture = end
                let swap = try host.advance(
                    expected: confirmed.id,
                    lastCapture: end,
                    stoppedLaunch: child.evidence.launch
                )
                try #require(swap.transaction.step == .exchange && swap.completed == completed)
                return try host.advance(expected: swap.id)
            }

            if callBeforeStop == trigger {
                let child = try #require(active)
                let current = child.evidence.launch
                let priorLaunches = launches
                try #require(completed.count == (trigger == .manual ? 0 : 1))
                try #require(
                    priorLaunches.last == current && priorLaunches.count == completed.count + 1
                )
                try #require(stop.sequence?.installed == sequence - 1)
                try #require(stop.transaction.previous == previous)
                safety = .call
                do {
                    _ = try stopAndExchange()
                    Issue.record("An active call allowed an update")
                    return
                } catch UpdateJournal.Failure.ineligible {}
                try #require(confirmation == nil && finalCapture == nil && swaps == 0)
                let pending = try #require(try journal.current())
                try #require(
                    pending.id != token && pending.transaction.step == .awaitingConfirmation
                )
                try #require(
                    pending.transaction.originalLaunch == current && pending.completed == completed
                )
                try #require(pending.sequence == stop.sequence)
                safety = .safe
                let reopened = coordinator(now: { UpdateProbeFixture.timestamp(base: legBase) })
                #expect(throws: UpdateJournal.Failure.conflict) {
                    try reopened.verifyBeforeStop(
                        expected: token,
                        installed: installed.root,
                        candidate: alternate.root
                    )
                }
                let state = try observe()
                try #require(state.runtime == .running(build: previous.build, launchID: current))
                try #require(try verifier.inspect(bundle: installed.root) == previous.build)
                try #require(try verifier.inspect(bundle: alternate.root) == candidate)
                try #require(active === child && launches == priorLaunches)
                try #require(
                    child.process.isRunning && child.process.processIdentifier == child.evidence.pid
                )
                try #require(try latest(current).updatedAt == nil)

                let beforeCleanup = UpdateProbeFixture.timestamp(base: legBase)
                try child.stop(finalBase: legBase)
                active = nil
                let end = try #require(try latest(current).updatedAt)
                try #require(
                    end >= beforeCleanup && end <= UpdateProbeFixture.timestamp(base: legBase)
                )
                let durable = try #require(try journal.current())
                try #require(durable.id == pending.id && durable.completed == completed)
                try #require(
                    durable.sequence == stop.sequence && durable.transaction.previous == previous
                )
                let rows = try database.moments.moments(
                    from: seed.timestamp,
                    to: end.addingTimeInterval(1)
                )
                try #require(rows.first == seed)
                try #require(rows.dropFirst().map(\.id) == priorLaunches)
                try #require(rows.compactMap(\.updatedAt) == completed.map(\.lastCapture) + [end])
                return
            }

            var checkpoint = try stopAndExchange()
            let steps: [Tx.Step] =
                rollback
                ? [.launch, .verify, .stopForRollback, .restore, .relaunch, .verifyRecovery]
                : [.launch, .verify]
            for step in steps {
                try #require(
                    checkpoint.transaction.step == step && checkpoint.completed == completed
                )
                checkpoint = try host.advance(expected: checkpoint.id)
            }
            try #require(swaps == (rollback ? 2 : 1))

            let launchID = try #require(active?.evidence.launch)
            let change = Tx.Transition(
                previous: previous,
                candidate: candidate,
                lastCapture: try #require(finalCapture),
                next: .init(
                    build: rollback ? previous.build : candidate,
                    start: try latest(launchID).timestamp
                )
            )
            let saved = try #require(try journal.current())
            let expected: Tx.Step = rollback ? .rolledBack(change) : .updated(change)
            try #require(saved.transaction.step == expected)
            try #require(change.captureGap > 0 && saved.transaction.activeLaunch == launchID)
            try #require(saved.sequence?.installed == 3 && saved.sequence?.highWater == sequence)
            origin = .continuing(expected: saved.id)
            completed.append(change)
            try #require(saved.completed == completed)
            previous = change.next
        }

        try #require(callBeforeStop == nil)
        try active?.stop()
        active = nil
        let reopened = try UpdateProbeFixture.open(in: root)
        let rows = try reopened.moments.moments(
            from: seed.timestamp,
            to: previous.start.addingTimeInterval(1)
        )
        try #require(rows.first == seed)
        try #require(rows.dropFirst().map(\.id) == launches)
        try #require(rows.compactMap(\.updatedAt) == completed.map(\.lastCapture))
        let durable = try #require(try journal.current())
        try #require(durable.completed == completed && completed.count == triggers.count)
        for (trigger, change) in zip(triggers, durable.completed) {
            let restored = change.next.build == change.previous.build
            print(
                "UPDATE_PROBE_V1 trigger=\(trigger) rollback=\(restored) "
                    + "from=\(change.previous.build.version) candidate=\(change.candidate.version) "
                    + "resumed=\(change.next.build.version) monotonicGapSeconds=\(change.captureGap)"
            )
        }
    }
}

@Test(arguments: ["", "-wal", "-shm", "-journal", "-schema.lock", "-keys.lock", "-purge-pending"])
func updateProcessHealthRejectsLinkedDatabaseFiles(suffix: String) throws {
    try withProbeDirectory { outside in
        let sentinel = outside.appendingPathComponent("sentinel")
        let bytes = Data("outside fixture".utf8)
        let files = FileManager.default
        try #require(
            files.createFile(
                atPath: sentinel.path,
                contents: bytes,
                attributes: [.posixPermissions: 0o600]
            )
        )
        try withProbeDirectory { root in
            let history = root.appendingPathComponent("history", isDirectory: true)
            let database = history.appendingPathComponent(RecallDatabase.fileName)
            if !suffix.isEmpty {
                try #require(
                    files.createFile(
                        atPath: database.path,
                        contents: Data(),
                        attributes: [.posixPermissions: 0o600]
                    )
                )
            }
            let target = database.path + suffix
            for hardLink in [false, true] {
                if hardLink {
                    try files.linkItem(atPath: sentinel.path, toPath: target)
                } else {
                    try files.createSymbolicLink(atPath: target, withDestinationPath: sentinel.path)
                }
                #expect(throws: UpdateProbeFixture.Failure.unsafePath) {
                    try UpdateProbeFixture.open(in: root)
                }
                try files.removeItem(atPath: target)
                #expect(try Data(contentsOf: sentinel) == bytes)
            }
        }
    }
}

@Test func updateProcessHealthRejectsRedirectedHistory() throws {
    try withProbeDirectory { outside in
        let link = try UpdateProbeFixture.root(id: UUID())
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        defer { try? FileManager.default.removeItem(at: link) }
        #expect(throws: UpdateProbeFixture.Failure.unsafePath) {
            try UpdateProbeFixture.open(in: link, create: true)
        }
        let target = outside.appendingPathComponent("history", isDirectory: true)
        try withProbeDirectory { root in
            let history = root.appendingPathComponent("history", isDirectory: true)
            try FileManager.default.removeItem(at: history)
            try FileManager.default.createSymbolicLink(at: history, withDestinationURL: target)
            #expect(throws: UpdateProbeFixture.Failure.unsafePath) {
                try UpdateProbeFixture.open(in: root, create: true)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        }
    }
}
