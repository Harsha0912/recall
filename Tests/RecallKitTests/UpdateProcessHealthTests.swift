import CryptoKit
import Darwin
import Foundation
import RecallCore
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

    init(app: StagedApp, products: URL, timestamp: Date) throws {
        let root = app.root.deletingLastPathComponent()
        let output = Pipe()
        process.currentDirectoryURL = root
        process.executableURL = app.url("MacOS/RecallApp")
        process.arguments = [String(Int(timestamp.timeIntervalSince1970))]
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
            let deadline = DispatchTime.now() + 30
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
        if exited.wait(timeout: .now() + 3) == .success { return }
        Issue.record("Probe failed to exit after closing its input")
        let pid = process.processIdentifier
        for signal in [SIGTERM, SIGKILL] {
            if pid > 1 && process.isRunning { _ = kill(pid, signal) }
            if exited.wait(timeout: .now() + 2) == .success { return }
        }
        Issue.record("Probe termination was not confirmed")
    }

    func stop(lastCapture: Date? = nil) throws {
        do {
            defer { Self.reap(process, input, exited) }
            if let lastCapture {
                let writer = input.fileHandleForWriting
                try #require(fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
                let line = String(Int(lastCapture.timeIntervalSince1970)) + "\n"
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

@Test func updateProcessHealthPreservesHistoryAcrossRollback() throws {
    let executable = try probeExecutable()
    try withProbeDirectory { root in
        let installed = StagedApp(
            root: root.appendingPathComponent("Fixture.app", isDirectory: true)
        )
        try installed.assemble()
        let history = root.appendingPathComponent("history", isDirectory: true)
        let database = try UpdateProbeFixture.open(in: root, create: true)
        let schema = try database.schemaVersion()
        let key = SymmetricKey(size: .bits256)
        var journal: UpdateJournal { UpdateJournal(directory: history, key: key) }
        let verifier = UpdateIdentity(check: signed)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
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
        func launch(_ build: UpdateBuild, at timestamp: Date) throws -> Probe {
            let child = try Probe(
                app: installed,
                products: executable.deletingLastPathComponent(),
                timestamp: timestamp
            )
            let evidence = child.evidence
            try #require(evidence.revision == build.revision && evidence.schema == build.schema)
            try #require(executables[build.revision] == evidence.inode)
            try #require(evidence.direct == 1 && evidence.mcp == 1)
            try #require(!launches.contains(evidence.launch))
            try #require(try latest(evidence.launch).timestamp == timestamp)
            launches.append(evidence.launch)
            return child
        }

        let original = try stage(installed, version: "2", revision: "a", mode: "keyword")
        var previous = Tx.Segment(build: original, start: start)
        var active: Probe? = try launch(original, at: start)
        defer { active = nil }
        try #require(active?.evidence.required == 1)
        var completed = [Tx.Transition]()

        for rollback in [false, true] {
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
            let approval = UpdateCheck.Approval(installed: previous.build, candidate: candidate)
            try verifier.verifyUpgrade(
                installed: installed.root,
                candidate: alternate.root,
                approval: approval
            )
            let check = UpdateCheck(
                installed: previous.build,
                candidate: candidate,
                approval: approval,
                benchmark: .active(since: start)
            )
            let now = start.addingTimeInterval(rollback ? 172_800 : 86_400)

            func observe(_ offset: TimeInterval) throws -> Tx.Observation {
                let build = try verifier.inspect(bundle: installed.root)
                let other = try verifier.inspect(bundle: alternate.root)
                var runtime = Tx.Runtime.stopped
                if let active {
                    try #require(
                        active.process.isRunning && active.evidence.revision == build.revision
                    )
                    runtime = .running(build: build, launchID: active.evidence.launch)
                }
                return Tx.Observation(
                    time: now.addingTimeInterval(offset),
                    safety: .safe,
                    verifiedInstalled: build,
                    verifiedAlternate: other,
                    schema: schema,
                    runtime: runtime
                )
            }

            let trigger: UpdateCheck.Trigger =
                rollback ? .daily(lastCheck: start.addingTimeInterval(86_400)) : .manual
            _ = try journal.begin(
                check: check,
                trigger: trigger,
                segment: previous,
                observation: observe(0)
            )

            func step(_ action: Tx.Step, _ offset: TimeInterval) throws {
                let saved = try #require(try journal.current())
                try #require(saved.transaction.step == action)
                try #require(saved.completed == completed)
                var health: Tx.Health?
                var lastCapture: Date?
                switch action {
                case .stop, .stopForRollback:
                    let child = try #require(active)
                    try child.stop(lastCapture: action == .stop ? now : nil)
                    active = nil
                    if action == .stop {
                        lastCapture = try latest(child.evidence.launch).updatedAt
                        try #require(lastCapture == now)
                    }
                case .exchange, .restore:
                    try #require(
                        renamex_np(installed.root.path, alternate.root.path, UInt32(RENAME_SWAP))
                            == 0
                    )
                case .launch, .relaunch:
                    active = try launch(
                        action == .launch ? candidate : previous.build,
                        at: now.addingTimeInterval(offset)
                    )
                case .verify, .verifyRecovery:
                    let evidence = try #require(active?.evidence)
                    try #require(evidence.required == (rollback && action == .verify ? -1 : 1))
                    health = Tx.Health(
                        launchID: evidence.launch,
                        firstCapture: try latest(evidence.launch).timestamp,
                        searchPassed: evidence.direct == 1,
                        mcpPassed: evidence.mcp == 1 && evidence.required == 1
                    )
                default:
                    Issue.record("Unexpected terminal step")
                    return
                }
                _ = try journal.reconcile(
                    expected: saved.id,
                    check: check,
                    observation: observe(offset),
                    stoppedAtLastCapture: lastCapture,
                    health: health,
                    rollbackSafe: schema == previous.build.schema
                )
            }

            try step(.stop, 1)
            try step(.exchange, 2)
            try step(.launch, 3)
            try step(.verify, 4)
            if rollback {
                try step(.stopForRollback, 5)
                try step(.restore, 6)
                try step(.relaunch, 7)
                try step(.verifyRecovery, 8)
            }

            let change = Tx.Transition(
                previous: previous,
                candidate: candidate,
                lastCapture: now,
                next: .init(
                    build: rollback ? previous.build : candidate,
                    start: now.addingTimeInterval(rollback ? 7 : 3)
                )
            )
            let saved = try #require(try journal.current())
            let expected: Tx.Step = rollback ? .rolledBack(change) : .updated(change)
            try #require(saved.transaction.step == expected)
            completed.append(change)
            try #require(saved.completed == completed)
            previous = change.next
        }

        try active?.stop()
        active = nil
        let reopened = try UpdateProbeFixture.open(in: root)
        let rows = try reopened.moments.moments(
            from: seed.timestamp,
            to: previous.start.addingTimeInterval(1)
        )
        #expect(rows.first == seed)
        #expect(rows.dropFirst().map(\.id) == launches)
        #expect(rows.compactMap(\.updatedAt) == completed.map(\.lastCapture))
        #expect(try journal.current()?.completed == completed)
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
