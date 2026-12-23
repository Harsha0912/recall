import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallKit

private typealias Report = UpdateAutomationReport

private let patience = TimeInterval(longestWait)

extension UpdateRecorder.Limits {
    fileprivate static var patient: Self {
        .init(stop: patience, launch: patience, health: patience, poll: 0.1)
    }

    fileprivate static var shortHealth: Self {
        .init(stop: patience, launch: 60, health: 5, poll: 0.1)
    }

    fileprivate static var shortStop: Self {
        .init(stop: 5, launch: patience, health: 5, poll: 0.1)
    }
}

private let recorderSource = #"""
    #include <CommonCrypto/CommonDigest.h>
    #include <fcntl.h>
    #include <limits.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <sys/time.h>
    #include <time.h>
    #include <unistd.h>

    static char root[PATH_MAX], data[PATH_MAX];

    static void up(char *path, int count) {
        while (count-- > 0) { char *slash = strrchr(path, '/'); if (slash) *slash = 0; }
    }

    static void slurp(const char *path, char *buffer, size_t size) {
        buffer[0] = 0;
        int fd = open(path, O_RDONLY);
        if (fd < 0) return;
        ssize_t count = read(fd, buffer, size - 1);
        close(fd);
        buffer[count > 0 ? count : 0] = 0;
    }

    static void stamp(char *out, time_t when) {
        struct tm parts;
        gmtime_r(&when, &parts);
        strftime(out, 32, "%Y-%m-%dT%H:%M:%SZ", &parts);
    }

    static void publish(const char *launch, const char *revision, const char *mode,
        time_t capture, int starting, int setup) {
        char now[32], captured[32], path[PATH_MAX], scratch[PATH_MAX], body[2048], saved[64];
        stamp(now, time(NULL));
        stamp(captured, capture);
        int failing = !strcmp(mode, "broken") || !strcmp(mode, "denied") || !strcmp(mode, "dbfail");
        if (failing || starting) capture = 0;
        int keeps = capture && strcmp(mode, "silent");
        snprintf(saved, sizeof saved, ",\"lastSavedAt\":\"%s\"", captured);
        const char *schema = setup || !strcmp(mode, "noschema") || !strcmp(mode, "broken")
            || !strcmp(mode, "dbfail") ? ""
            : !strcmp(mode, "schema8") ? ",\"databaseSchema\":8" : ",\"databaseSchema\":7";
        snprintf(body, sizeof body,
            "{\"pid\":%d,\"version\":\"2\",\"accessibilityTrusted\":true,"
            "\"state\":\"%s\",\"writtenAt\":\"%s\",\"revision\":\"%s\","
            "\"launchID\":\"%s\",\"updateReady\":%s%s%s%s%s%s%s}",
            getpid(), starting ? "starting"
                : !strcmp(mode, "broken") || !strcmp(mode, "dbfail") ? "error"
                : !strcmp(mode, "denied") ? "needs-permission" : "recording",
            now, revision, launch,
            !starting && strcmp(mode, "busy") ? "true" : "false", schema,
            capture ? ",\"lastCaptureAt\":\"" : "", capture ? captured : "", capture ? "\"" : "",
            keeps ? saved : "",
            starting && !strcmp(mode, "upgrading")
                ? ",\"message\":\"Upgrading the database: 1 of 2 moments (50%)\""
            : setup ? ",\"message\":\"Setup pending\""
            : !starting && !strcmp(mode, "dbfail") ? ",\"message\":\"synthetic open failure\""
            : "");
        snprintf(path, sizeof path, "%s/app-status.json", data);
        snprintf(scratch, sizeof scratch, "%s/.app-status-%d", data, getpid());
        int fd = open(scratch, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd < 0) return;
        write(fd, body, strlen(body));
        close(fd);
        rename(scratch, path);
    }

    static double seconds(void) {
        struct timeval now;
        gettimeofday(&now, NULL);
        return now.tv_sec + now.tv_usec / 1e6;
    }

    int main(int argc, char **argv) {
        char mode[64], revision[64], path[PATH_MAX], control[PATH_MAX], given[PATH_MAX];
        static char initial[16384], current[16384];
        if (!realpath(argv[0], root)) return 2;
        up(root, 3);
        strcpy(data, root);
        up(data, 1);
        const char *folder = getenv("RECALL_DATA_DIR");
        if (!folder || !realpath(folder, given) || strcmp(given, data)) return 4;
        snprintf(path, sizeof path, "%s/Contents/Resources/mode", root);
        slurp(path, mode, sizeof mode);
        snprintf(path, sizeof path, "%s/Contents/Resources/revision", root);
        slurp(path, revision, sizeof revision);
        const char *launch = getenv("RECALL_UPDATE_LAUNCH_ID");
        if (!launch) launch = "00000000-0000-4000-8000-000000000000";
        if (!strcmp(mode, "panic")) return 3;
        if (!strcmp(mode, "impostor")) launch = "00000000-0000-4000-8000-0000000000FF";
        snprintf(control, sizeof control, "%s/control.json", data);
        snprintf(path, sizeof path, "%s/update-runner.json", data);
        slurp(control, initial, sizeof initial);
        double begin = seconds(), seen = 0;
        int refused = 0, published = 0;
        time_t capture = 0;
        for (;;) {
            double up = !strcmp(mode, "slowstart") ? 2.5
                : !strcmp(mode, "stuck") || !strcmp(mode, "upgrading") ? 1e9 : 0.8;
            double elapsed = seconds() - begin;
            int starting = elapsed < up;
            int setup = starting && strcmp(mode, "upgrading") && elapsed < (up < 0.4 ? up : 0.4);
            if (!capture && elapsed >= up + 0.7) capture = time(NULL);
            int silent = (!strcmp(mode, "dbfail") && !starting && published)
                || (!strcmp(mode, "hang") && capture && published > 1);
            if (silent && !strcmp(mode, "hang")) {
                snprintf(given, sizeof given, "%s/../quiet", data);
                int fd = open(given, O_WRONLY | O_CREAT, 0600);
                if (fd >= 0) close(fd);
            }
            if (!silent) {
                publish(launch, revision, mode, capture, starting, setup);
                if ((!strcmp(mode, "dbfail") && !starting) || (!strcmp(mode, "hang") && capture))
                    published++;
            }
            static char hold[PATH_MAX];
            snprintf(hold, sizeof hold, "%s/../hold-%s", data, revision);
            int held = !access(hold, F_OK);
            slurp(control, current, sizeof current);
            if (strcmp(current, initial) && strstr(current, "\"quit\"")) return 0;
            if (!refused && strstr(current, "\"updateStop\"") && strstr(current, launch)) {
                if (!seen) seen = seconds();
                if (seconds() - seen >= 0.3 && !held) {
                    static char enrolled[4096];
                    slurp(path, enrolled, sizeof enrolled);
                    int source = strstr(enrolled, revision) != NULL;
                    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
                    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1], bound[100];
                    CC_SHA256(enrolled, (CC_LONG)strlen(enrolled), digest);
                    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) sprintf(hex + 2 * i, "%02x", digest[i]);
                    snprintf(bound, sizeof bound, "\"enrollment\" : \"%s\"", hex);
                    const char *role = source ? "\"role\" : \"forward\"" : "\"role\" : \"rollback\"";
                    int ready = !starting && strcmp(mode, "busy") && strcmp(mode, "broken")
                        && strcmp(mode, "denied") && strcmp(mode, "dbfail");
                    if (strstr(current, "\"callMode\" : true") || strstr(current, "\"paused\" : true")
                        || access(path, F_OK) || !strcmp(mode, "stubborn") || (source && !ready)
                        || !strstr(current, bound) || !strstr(current, role))
                        refused = 1;
                    else
                        return 0;
                }
            }
            usleep(100000);
        }
    }
    """#

private let recorderBinary = Task<URL, any Error> {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-runner-fixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appendingPathComponent("recorder.c")
    let binary = folder.appendingPathComponent("recorder")
    try Data(recorderSource.utf8).write(to: source)
    let compiler = try await runProcess(
        URL(fileURLWithPath: "/usr/bin/xcrun"),
        ["clang", "-arch", "arm64", "-O1", "-o", binary.path, source.path]
    )
    try #require(compiler.status == 0, "\(compiler.output)")
    return binary
}

private final class Processes: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [pid_t] = []
    private var reaped: Set<pid_t> = []
    private(set) var launches: [UUID] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    private var stored: [UUID] = []

    func spawn(_ request: UpdateLaunchRequest) throws {
        let executable = request.bundle.appendingPathComponent("Contents/MacOS/RecallApp").path
        let pid = try UpdateProcessHost.Platform.spawn([executable], environment: request.pairs)
        let id = try #require(request.environment[UpdateLaunchID.environmentKey].flatMap(UUID.init))
        lock.withLock {
            all.append(pid)
            stored.append(id)
        }
        Thread.detachNewThread { [self] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            lock.withLock { _ = reaped.insert(pid) }
        }
    }

    var alive: [pid_t] { lock.withLock { all.filter { !reaped.contains($0) } } }

    func stopAll() {
        for pid in alive { kill(pid, SIGKILL) }
        do {
            try waitOnThisThread("the killed recorders to end") { alive.isEmpty }
        } catch {
            Issue.record(error)
        }
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Report?
    var value: Report? { lock.withLock { stored } }
    func set(_ report: Report) { lock.withLock { stored = report } }
}

private final class Handoff: @unchecked Sendable {
    private let lock = NSLock()
    private var runner: UpdateRunner?
    init(_ runner: UpdateRunner) { self.runner = runner }
    func take() -> UpdateRunner? {
        lock.withLock {
            defer { runner = nil }
            return runner
        }
    }
}

private final class Checks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var searches: Int { lock.withLock { count } }
    func searched() { lock.withLock { count += 1 } }
}

private func writePrivately(_ data: Data, to url: URL) -> Bool {
    unlink(url.path)
    let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return false }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    return (try? handle.write(contentsOf: data)) != nil
}

private struct Rig {
    let workspace: URL
    let installed: URL
    let old: UpdateBuild
    let new: UpdateBuild
    let gate: UpdateAssessment
    let processes: Processes
    let checks: Checks

    var platform: UpdateProcessHost.Platform {
        .init(
            inspect: UpdateProcessProbe.inspect,
            spawn: processes.spawn,
            now: Date.init,
            pause: { Thread.sleep(forTimeInterval: $0) }
        )
    }

    func runner(
        placed: Bool = true,
        probes: Bool = true,
        steps: Int = 12,
        limits: UpdateRecorder.Limits = .init(stop: patience, launch: 4, health: 5, poll: 0.1)
    ) -> UpdateRunner {
        let checks = self.checks
        var runner = UpdateRunner(
            workspace: workspace,
            placed: placed,
            assessment: gate,
            platform: platform,
            probes: probes
                ? .init(
                    search: { _ in
                        checks.searched()
                        return .passed
                    },
                    mcp: { .passed }
                )
                : nil
        )
        runner.limits = limits
        runner.stepLimit = steps
        runner.interval = 0.2
        return runner
    }

    var current: UpdateBuild { get throws { try gate.identity.inspect(bundle: installed) } }

    var status: AppStatus? {
        try? UpdateLocalFile.decode(
            AppStatus.self,
            Data(contentsOf: AppStatusFile.url(in: workspace))
        )
    }

    var quitRequested: Bool {
        (try? RecordingControl(dataDirectory: workspace).read().updateStop) != nil
    }

    func onStopRequest(
        target: Int = 0,
        _ change: @escaping @Sendable (URL) -> Void
    ) throws {
        let workspace = self.workspace
        let processes = self.processes
        let revision = (target == 0 ? old : new).revision
        let hold = workspace.deletingLastPathComponent()
            .appendingPathComponent("hold-\(revision)")
        try Data().write(to: hold)
        Thread.detachNewThread {
            do {
                try waitOnThisThread("the stop request") {
                    let launches = processes.launches
                    let control = RecordingControl(dataDirectory: workspace)
                    return launches.count > target
                        && (try? control.read().updateStop?.launchID) == launches[target]
                }
                change(workspace)
                try FileManager.default.removeItem(at: hold)
            } catch {
                Issue.record(error)
            }
        }
    }

    func onLaunch(_ index: Int, _ change: @escaping @Sendable (URL) -> Void) {
        let workspace = self.workspace
        let processes = self.processes
        Thread.detachNewThread {
            do {
                try waitOnThisThread("the launch") { processes.launches.count > index }
                change(workspace)
            } catch {
                Issue.record(error)
            }
        }
    }

    var control: Data? {
        try? Data(contentsOf: workspace.appendingPathComponent(RecordingControl.fileName))
    }

    func enrollment(_ source: UpdateBuild? = nil, for duration: TimeInterval = 3600) -> Data {
        let build = source ?? old
        let until = ISO8601DateFormatter().string(from: Date().addingTimeInterval(duration))
        let body = """
            {"activate":true,"notAfter":"\(until)",\
            "source":{"digest":"\(build.digest)","revision":"\(build.revision)"}}
            """
        return Data(body.utf8)
    }

    func enroll(_ source: UpdateBuild? = nil, for duration: TimeInterval = 3600) throws {
        try write(
            enrollment(source, for: duration),
            to: workspace.appendingPathComponent(UpdateEnrollment.fileName)
        )
    }

    func key() throws {
        let folder = workspace.appendingPathComponent("update-session", isDirectory: true)
        if mkdir(folder.path, 0o700) != 0 { try #require(errno == EEXIST) }
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try write(bytes, to: folder.appendingPathComponent("runner-key"))
    }

    func write(_ data: Data, to url: URL) throws {
        try #require(writePrivately(data, to: url))
    }

    func launchOriginal() throws -> UUID {
        let id = UUID()
        try processes.spawn(
            UpdateLaunchRequest(
                bundle: installed,
                launchID: id,
                workspace: workspace,
                inheriting: [:]
            )
        )
        try waitOnThisThread("the first capture") {
            status?.launchID == id && status?.lastCaptureAt != nil
        }
        return id
    }

    func waitForSilence() throws {
        let quiet = workspace.deletingLastPathComponent().appendingPathComponent("quiet")
        try waitOnThisThread("the recorder to fall silent") {
            FileManager.default.fileExists(atPath: quiet.path)
        }
    }

    func offerAndApprove(_ runner: UpdateRunner) throws {
        #expect(runner.run().phase == .offered)
        let other = self.runner()
        let offer = try #require(other.currentOffer())
        #expect(throws: (any Error).self) { try other.approve(offer: UUID()) }
        _ = try other.approve(offer: offer.id)
    }
}

private final class ProbeScript {
    private let answers: [UpdateRecorder.Probe]
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var clock: Date
    private(set) var calls = 0

    init(_ answers: [UpdateRecorder.Probe]) {
        self.answers = answers
        clock = start
    }

    var elapsed: TimeInterval { clock.timeIntervalSince(start) }

    func recorder() -> UpdateRecorder {
        var recorder = UpdateRecorder(
            signalStop: nil,
            start: nil,
            runtime: { .unknown },
            stoppedSource: { throw UpdateJournal.Failure.ineligible },
            probe: { _ in
                defer { self.calls += 1 }
                return self.answers[min(self.calls, self.answers.count - 1)]
            },
            now: { self.clock },
            pause: { self.clock.addTimeInterval($0) }
        )
        recorder.limits = .init(stop: 5, launch: 5, health: 10, poll: 1)
        return recorder
    }
}

private actor RigSlots {
    static let shared = RigSlots(max(8, ProcessInfo.processInfo.activeProcessorCount))

    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    func acquire() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

@available(macOS 15.0, *)
private final class BlockingThreads: TaskExecutor {
    static let shared = BlockingThreads()

    private let queue = DispatchQueue(label: "update-runner-rigs", attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}

private func offTheCooperativePool(_ work: () throws -> Void) async throws {
    await RigSlots.shared.acquire()
    let outcome: Result<Void, any Error>
    if #available(macOS 15.0, *) {
        outcome = await withTaskExecutorPreference(BlockingThreads.shared) {
            Result { try work() }
        }
    } else {
        outcome = Result { try work() }
    }
    await RigSlots.shared.release()
    try outcome.get()
}

private func rig(
    old oldMode: String = "normal",
    new newMode: String = "normal",
    _ body: (Rig) throws -> Void
) async throws {
    let binary = try await recorderBinary.value
    try await offTheCooperativePool {
        try riggedInPlace(binary, old: oldMode, new: newMode, body)
    }
}

private func riggedInPlace(
    _ binary: URL,
    old oldMode: String,
    new newMode: String,
    _ body: (Rig) throws -> Void
)
    throws
{
    try staged { oldFixture in
        try staged { newFixture in
            let signer = Curve25519.Signing.PrivateKey()
            for (fixture, revision, sequence, mode) in [
                (oldFixture, "a", "4", oldMode), (newFixture, "b", "6", newMode),
            ] {
                var app = fixture
                let full = String(repeating: revision, count: 40)
                app.info["RecallRevision"] = full
                app.info["RecallUpdateChannel"] = "stable"
                app.info["RecallUpdateReviewKey"] =
                    signer.publicKey.rawRepresentation.base64EncodedString()
                app.info["RecallUpdateSequence"] = sequence
                try app.save()
                let executable = app.url("MacOS/RecallApp")
                try FileManager.default.removeItem(at: executable)
                try FileManager.default.copyItem(at: binary, to: executable)
                try app.write(Data(mode.utf8), "Resources/mode")
                try app.write(Data(full.utf8), "Resources/revision")
            }
            let workspace = oldFixture.root.deletingLastPathComponent()
                .appendingPathComponent("workspace", isDirectory: true)
            try #require(mkdir(workspace.path, 0o700) == 0)
            try RecordingControl(dataDirectory: workspace).write(RecordingState())
            let installed = workspace.appendingPathComponent("Current.app", isDirectory: true)
            try FileManager.default.copyItem(at: oldFixture.root, to: installed)
            let identity = UpdateIdentity(check: signed)
            let gate = UpdateAssessment(
                channel: "stable",
                publicKey: signer.publicKey,
                identity: identity
            )
            let now = Int64(Date().timeIntervalSince1970)
            let producer = UpdateProducer(assessment: gate, now: Date.init)
            let payload = try producer.proposal(
                installed: installed,
                candidate: newFixture.root,
                installedSequence: 4,
                candidateSequence: 6,
                issuedAt: now - 10,
                expiresAt: now + 3600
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
            let processes = Processes()
            defer { processes.stopAll() }
            try body(
                Rig(
                    workspace: workspace,
                    installed: installed,
                    old: try identity.inspect(bundle: installed),
                    new: try identity.inspect(bundle: newFixture.root),
                    gate: gate,
                    processes: processes,
                    checks: Checks()
                )
            )
        }
    }
}

@Suite
struct UpdateRunnerTests {
    @Test func staysLockedUntilEveryOperatorPrerequisiteHolds() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            let bare = rig.runner().run()
            #expect(bare.phase == .waiting && bare.wait == .notAuthorized)
            #expect(bare.blockers == [.enrollment, .activationSession])
            #expect(bare.running == String(rig.old.revision.prefix(12)))
            #expect(try Report.read(in: rig.workspace) == bare)
            #expect(
                rig.runner(placed: false, probes: false).run().blockers
                    == [.workspace, .enrollment, .activationSession, .healthProbe]
            )
            try rig.key()
            try rig.enroll(rig.new)
            #expect(rig.runner().run().blockers == [.enrollment])
            try rig.enroll(for: 8 * 24 * 60 * 60)
            #expect(rig.runner().run().blockers == [.enrollment])
            try rig.enroll(for: -60)
            #expect(rig.runner().run().blockers == [.enrollment])
            #expect(rig.runner().currentOffer() == nil)
            #expect(throws: (any Error).self) { try rig.runner().approve(offer: UUID()) }
            #expect(!rig.quitRequested && rig.processes.launches.count == 1)
            #expect(try rig.current == rig.old)
            #expect(
                try Report.read(in: rig.workspace).phase == .waiting
                    && !FileManager.default.fileExists(
                        atPath: rig.workspace.appendingPathComponent("update-journal").path
                    )
            )
        }
    }

    @Test func switchesTheRealProcessOnlyAfterTheExactOfferIsApproved() async throws {
        try await rig { rig in
            let original = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .patient)
            #expect(runner.run().phase == .offered)
            #expect(runner.run().phase == .offered)
            #expect(!rig.quitRequested && rig.processes.alive.count == 1)
            try rig.offerAndApprove(runner)
            let updated = runner.run()
            #expect(updated.phase == .updated, "\(updated)")
            #expect(updated.running == String(rig.new.revision.prefix(12)))
            let gap = try #require(updated.recovery)
            #expect(!gap.restored && gap.captureGapSeconds > 0 && gap.captureGapSeconds < 10)
            #expect(try rig.current == rig.new)
            let launched = try #require(rig.processes.launches.last)
            #expect(rig.processes.launches == [original, launched])
            #expect(rig.status?.launchID == launched && rig.processes.alive.count == 1)
            #expect(rig.checks.searches >= 1)
            #expect(try Report.read(in: rig.workspace) == updated)
            let json = try String(
                contentsOf: rig.workspace.appendingPathComponent(Report.fileName),
                encoding: .utf8
            )
            #expect(!json.contains(rig.workspace.path) && !json.contains(rig.old.digest))
            #expect(runner.run().phase == .updated && rig.processes.launches.count == 2)
        }
    }

    @Test func callModeHoldsTheSwitchWithoutStoppingTheRecorder() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            try rig.offerAndApprove(runner)
            _ = try RecordingControl(dataDirectory: rig.workspace).update { $0.callMode = true }
            let held = runner.run()
            #expect(held.phase == .waiting && held.wait == .call, "\(held)")
            #expect(!rig.quitRequested && rig.processes.launches.count == 1)
            #expect(rig.processes.alive.count == 1)
            #expect(try rig.current == rig.old)
            #expect(runner.currentOffer() == nil)
            _ = try RecordingControl(dataDirectory: rig.workspace).update { $0.callMode = false }
            #expect(runner.run().phase == .offered)
            #expect(runner.currentOffer()?.requested == false)
            #expect(!rig.quitRequested && rig.processes.launches.count == 1)
        }
    }

    @Test func busyRecorderCannotBeApproved() async throws {
        try await rig(old: "busy") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            #expect(runner.run().phase == .offered)
            let offer = try #require(runner.currentOffer())
            #expect(throws: (any Error).self) { try runner.approve(offer: offer.id) }
            #expect(runner.run().phase == .offered && !rig.quitRequested)
        }
    }

    @Test func statusNamingAnotherProcessIsNeverTrusted() async throws {
        try await rig { rig in
            try rig.key()
            try rig.enroll()
            var claim = AppStatus(
                pid: getpid(),
                version: "2",
                accessibilityTrusted: true,
                state: .recording,
                lastCaptureAt: Date(),
                writtenAt: Date()
            )
            claim.buildStamp = AppBuildStamp(revision: rig.old.revision, verificationRevision: nil)
            claim.launchID = UUID()
            claim.updateReady = true
            claim.databaseSchema = 7
            try AppStatusFile.write(claim, in: rig.workspace)
            let report = rig.runner().run()
            #expect(report.phase == .waiting && report.wait == .ineligible, "\(report)")
            #expect(report.running == nil && rig.runner().currentOffer() == nil)
            #expect(!rig.quitRequested && rig.processes.launches.isEmpty)
        }
    }

    @Test func oneCommandHoldsTheOfferUntilASeparateApprovalArrives() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let handoff = Handoff(rig.runner(limits: .patient))
            let result = Box()
            Thread.detachNewThread {
                if let runner = handoff.take() { result.set(runner.run(window: patience)) }
            }
            try waitOnThisThread("the offer") { rig.runner().currentOffer() != nil }
            #expect(rig.runner().run().wait == .busy)
            let offer = try #require(rig.runner().currentOffer())
            _ = try rig.runner().approve(offer: offer.id)
            try waitOnThisThread("the runner's answer") { result.value != nil }
            #expect(result.value?.phase == .updated, "\(String(describing: result.value))")
            #expect(try rig.current == rig.new)
        }
    }

    @Test func stopThatNeverFinishesNeedsAttentionAndIsNotRepeated() async throws {
        try await rig(old: "stubborn") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortStop)
            try rig.offerAndApprove(runner)
            #expect(runner.run().phase == .attention)
            let control = try Data(
                contentsOf: rig.workspace.appendingPathComponent(RecordingControl.fileName)
            )
            #expect(runner.run().phase == .attention)
            #expect(
                try Data(
                    contentsOf: rig.workspace.appendingPathComponent(RecordingControl.fileName)
                ) == control
            )
            #expect(rig.processes.launches.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func candidateWithoutSavedCapturesHoldsWithoutRollingBack() async throws {
        try await rig(new: "silent") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortHealth)
            try rig.offerAndApprove(runner)
            let held = runner.run()
            #expect(held.phase == .waiting && held.recovery == nil, "\(held)")
            #expect(held.running == String(rig.new.revision.prefix(12)))
            #expect(try rig.current == rig.new)
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
            #expect(runner.run().phase == .waiting)
            #expect(rig.processes.launches.count == 2 && rig.checks.searches == 0)
        }
    }

    @Test(arguments: ["denied", "broken"])
    func candidateFailingBeforeAnyCaptureRollsBackExactlyOnce(_ fault: String) async throws {
        try await rig(new: fault) { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let lastSaved = try #require(rig.status?.lastSavedAt)
            let runner = rig.runner(limits: .shortHealth)
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .rolledBack, "\(report)")
            #expect(report.running == String(rig.old.revision.prefix(12)))
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            #expect(rig.status?.launchID == rig.processes.launches.last)
            let recovery = try #require(report.recovery)
            let restarted = try #require(rig.status?.lastSavedAt)
            #expect(recovery.restored)
            #expect(recovery.captureGapSeconds == restarted.timeIntervalSince(lastSaved))
            #expect(runner.run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func healthWaitEndsOnACaptureOrAFailureThatLastsTheGraceAndOtherwiseRunsToTheLimit()
        throws
    {
        let none = UpdateRecorder.Probe(firstCapture: nil, searchPassed: false, mcpPassed: false)
        let failed = UpdateRecorder.Probe(
            firstCapture: nil,
            searchPassed: false,
            mcpPassed: false,
            failed: true
        )
        let saved = Date(timeIntervalSince1970: 1_000_005)
        let captured = UpdateRecorder.Probe(
            firstCapture: saved,
            searchPassed: true,
            mcpPassed: true
        )
        let flapping =
            [none] + Array(repeating: [failed, failed, failed, none], count: 3).flatMap { $0 }
        for (answers, capture, waited, calls) in [
            ([none], nil, 10.0, 12), ([none, none, failed], nil, 6, 8),
            ([none, failed, failed, none, failed], nil, 8, 10), (flapping, nil, 10, 12),
            ([none, none, captured], saved, 1, 3),
        ] as [([UpdateRecorder.Probe], Date?, TimeInterval, Int)] {
            let script = ProbeScript(answers)
            let id = UUID()
            let health = try script.recorder().health(id)
            #expect(health.launchID == id && health.firstCapture == capture)
            #expect(health.searchPassed == (capture != nil) && health.mcpPassed == (capture != nil))
            #expect(script.elapsed == waited && script.calls == calls, "\(answers.count)")
        }
    }

    @Test func onlyACandidateWhoseDatabaseNeverOpenedEndsTheHealthWaitEarly() async throws {
        try await rig(old: "hang") { rig in
            let id = try rig.launchOriginal()
            try rig.waitForSilence()
            var status = try #require(rig.status)
            let workspace = rig.workspace
            let enrolled = workspace.appendingPathComponent(UpdateEnrollment.fileName)
            func probe(
                _ launch: UUID,
                enrolled source: UpdateBuild?,
                health: TimeInterval = 3
            ) throws -> UpdateRecorder.Probe {
                status.writtenAt = Date()
                try AppStatusFile.write(status, in: workspace)
                if let source { try rig.enroll(source) } else { unlink(enrolled.path) }
                let recorder = UpdateProcessHost(
                    workspace: workspace,
                    identity: rig.gate.identity,
                    platform: rig.platform
                ).recorder(
                    limits: .init(stop: 5, launch: 4, health: health, poll: 0.1),
                    enrollment: { try? UpdateEnrollment.read(in: workspace, at: Date()) },
                    search: { _ in .passed },
                    mcp: { .passed }
                )
                return try recorder.probe(launch)
            }
            status.lastSavedAt = nil
            status.state = .error
            status.message = "synthetic open failure"
            status.databaseSchema = nil
            let candidate = try probe(id, enrolled: rig.new)
            #expect(candidate.failed && candidate.firstCapture == nil)
            #expect(try !probe(id, enrolled: rig.old).failed)
            #expect(try !probe(id, enrolled: nil).failed)
            #expect(throws: (any Error).self) { try probe(UUID(), enrolled: rig.new) }
            status.sources = ["Screen text: on"]
            #expect(try !probe(id, enrolled: rig.new).failed)
            status.sources = nil
            for (state, schema) in [
                (AppStatus.State.error, 7), (.needsPermission, nil), (.needsPermission, 7),
            ] as [(AppStatus.State, Int?)] {
                status.state = state
                status.databaseSchema = schema
                #expect(try !probe(id, enrolled: rig.new).failed, "\(state) \(schema ?? 0)")
            }
            status.databaseSchema = nil
            for (state, message) in [
                (AppStatus.State.recording, nil), (.starting, nil), (.starting, "Setup pending"),
            ] as [(AppStatus.State, String?)] {
                status.state = state
                status.message = message
                let early = try probe(id, enrolled: rig.new, health: 3_600)
                #expect(!early.failed && early.firstCapture == nil, "\(state)")
            }
            #expect(!rig.quitRequested && rig.processes.alive.count == 1)
        }
    }

    @Test func candidateWhoseDatabaseNeverOpensRollsBackBeforeTheHealthLimit() async throws {
        try await rig(new: "broken") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            var runner = rig.runner(limits: .patient)
            runner.limits.health = 40
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .rolledBack, "\(report)")
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            let gap = try #require(report.recovery?.captureGapSeconds)
            #expect(gap < 40, "\(gap)")
            #expect(runner.run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func candidateWhoseDatabaseFailsOnceRollsBackWithoutAnotherStatus() async throws {
        try await rig(new: "dbfail") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let lastSaved = try #require(rig.status?.lastSavedAt)
            var runner = rig.runner(limits: .shortHealth)
            runner.host.freshness = 3
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .rolledBack, "\(report)")
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            let recovery = try #require(report.recovery)
            let restarted = try #require(rig.status?.lastSavedAt)
            #expect(recovery.restored)
            #expect(recovery.captureGapSeconds == restarted.timeIntervalSince(lastSaved))
            #expect(
                (try? RecordingControl(dataDirectory: rig.workspace).read().updateStop?.launchID)
                    == rig.processes.launches[1]
            )
            #expect(runner.run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func sourceWhoseStatusWentStaleIsNeverOfferedOrStopped() async throws {
        try await rig(old: "hang") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            var runner = rig.runner(limits: .init(stop: patience, launch: 1, health: 2, poll: 0.1))
            runner.host.freshness = 1
            try rig.waitForSilence()
            let written = try #require(rig.status?.writtenAt)
            try waitOnThisThread("the status to go stale") {
                Date().timeIntervalSince(written) > runner.host.freshness
            }
            let held = runner.run()
            #expect(held.phase == .waiting && held.wait == .ineligible, "\(held)")
            #expect(held.running == String(rig.old.revision.prefix(12)))
            #expect(runner.currentOffer() == nil && !rig.quitRequested)
            #expect(rig.processes.alive.count == 1 && rig.processes.launches.count == 1)
        }
    }

    private func dispatcher(_ rig: Rig, freshness: TimeInterval) -> UpdateRecorder {
        var host = UpdateProcessHost(
            workspace: rig.workspace,
            identity: rig.gate.identity,
            platform: rig.platform
        )
        host.freshness = freshness
        let workspace = rig.workspace
        return host.recorder(
            limits: .init(stop: 5, launch: 4, health: 5, poll: 0.1),
            enrollment: { try? UpdateEnrollment.read(in: workspace, at: Date()) },
            search: { _ in .passed },
            mcp: { .passed }
        )
    }

    @Test(arguments: ["stale", "paused", "notReady", "starting", "error"])
    func finalForwardStopRefusesASourceThatChangedAfterReadiness(_ change: String) async throws {
        try await rig(old: "hang") { rig in
            let id = try rig.launchOriginal()
            try rig.waitForSilence()
            var status = try #require(rig.status)
            #expect(status.lastSavedAt != nil && status.state == .recording)
            var freshness: TimeInterval = 3_600
            status.writtenAt = Date()
            switch change {
            case "stale":
                freshness = 0.5
                status.writtenAt = Date().addingTimeInterval(-1.2)
            case "paused": status.state = .paused
            case "notReady": status.updateReady = false
            case "starting": status.state = .starting
            default: status.state = .error
            }
            try AppStatusFile.write(status, in: rig.workspace)
            try rig.enroll()
            let recorder = dispatcher(rig, freshness: freshness)
            #expect(throws: (any Error).self) { try recorder.signalStop?(id) }
            #expect(!rig.quitRequested)
            #expect(rig.processes.alive.count == 1)
        }
    }

    @Test func finalForwardStopGoesOutForAFreshReadySource() async throws {
        try await rig { rig in
            let id = try rig.launchOriginal()
            try rig.enroll()
            try dispatcher(rig, freshness: 3_600).signalStop?(id)
            #expect(rig.quitRequested)
            try waitOnThisThread("the recorder to stop") { rig.processes.alive.isEmpty }
        }
    }

    @Test func candidateThatStartsSlowlyCompletesInOnePass() async throws {
        try await rig(new: "slowstart") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .patient)
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .updated, "\(report)")
            #expect(try rig.current == rig.new)
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
        }
    }

    @Test func candidateStuckStartingRollsBackAfterTheHealthLimit() async throws {
        try await rig(new: "stuck") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortHealth)
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .rolledBack, "\(report)")
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            #expect(runner.run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func candidateUpgradingItsDatabaseIsNeverStoppedOrRolledBack() async throws {
        try await rig(new: "upgrading") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .init(stop: patience, launch: 1, health: 2, poll: 0.1))
            try rig.offerAndApprove(runner)
            let held = runner.run()
            #expect(held.phase == .waiting && held.wait == .uncertain, "\(held)")
            #expect(held.running == String(rig.new.revision.prefix(12)))
            #expect(try rig.current == rig.new)
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
            let target = rig.processes.launches[1]
            #expect(
                (try? RecordingControl(dataDirectory: rig.workspace).read().updateStop?.launchID)
                    != target
            )
        }
    }

    @Test(arguments: ["pause", "call", "revoke"])
    func holdDuringCandidateStartupStopsThePassWithoutRelaunching(_ hold: String) async throws {
        try await rig(new: "slowstart") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .patient)
            try rig.offerAndApprove(runner)
            rig.onLaunch(1) { workspace in
                switch hold {
                case "pause":
                    _ = try? RecordingControl(dataDirectory: workspace).update { $0.paused = true }
                case "call":
                    _ = try? RecordingControl(dataDirectory: workspace).update {
                        $0.callMode = true
                    }
                default:
                    unlink(workspace.appendingPathComponent(UpdateEnrollment.fileName).path)
                }
            }
            let held = runner.run()
            #expect(held.phase == .waiting && held.wait != .uncertain, "\(held)")
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
            #expect(try rig.current == rig.new)
            _ = try RecordingControl(dataDirectory: rig.workspace).update {
                $0.paused = false
                $0.callMode = false
            }
            try rig.enroll()
            let resumed = rig.runner(limits: .patient).run()
            #expect(resumed.phase == .updated, "\(resumed)")
            #expect(rig.processes.launches.count == 2)
        }
    }

    @Test func restartedRunnersCarryAStartingCandidateToCompletion() async throws {
        try await rig(new: "slowstart") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let first = rig.runner(steps: 1, limits: .patient)
            try rig.offerAndApprove(first)
            var report = first.run()
            var passes = 1
            while report.phase == .switching && passes < 25 {
                report = rig.runner(steps: 1, limits: .patient).run()
                passes += 1
            }
            #expect(report.phase == .updated, "\(report) after \(passes) passes")
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
        }
    }

    @Test func sourceWithoutASavedCaptureIsNeverStopped() async throws {
        try await rig(old: "silent") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            try rig.offerAndApprove(runner)
            let held = runner.run()
            #expect(held.phase == .waiting, "\(held)")
            #expect(!rig.quitRequested && rig.processes.launches.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func callBeforeTheRollbackStopHoldsThenRecoversOnce() async throws {
        try await rig(new: "denied") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortHealth)
            try rig.offerAndApprove(runner)
            rig.onLaunch(1) { workspace in
                _ = try? RecordingControl(dataDirectory: workspace).update { $0.callMode = true }
            }
            let held = runner.run()
            #expect(held.phase == .waiting && held.wait == .call, "\(held)")
            #expect(try rig.current == rig.new)
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
            let target = rig.processes.launches[1]
            #expect(
                (try? RecordingControl(dataDirectory: rig.workspace).read().updateStop?.launchID)
                    != target
            )
            _ = try RecordingControl(dataDirectory: rig.workspace).update { $0.callMode = false }
            let report = runner.run()
            #expect(report.phase == .rolledBack, "\(report)")
            #expect(try rig.current == rig.old)
            #expect(runner.run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func rollbackInterruptedAtEveryStepRecoversExactlyOnce() async throws {
        try await rig(new: "denied") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let first = rig.runner(steps: 1, limits: .shortHealth)
            try rig.offerAndApprove(first)
            var report = first.run()
            var passes = 1
            while report.phase == .switching && passes < 25 {
                report = rig.runner(steps: 1, limits: .shortHealth).run()
                passes += 1
            }
            #expect(report.phase == .rolledBack, "\(report) after \(passes) passes")
            #expect(passes > 3)
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            #expect(rig.runner().run().phase == .rolledBack && rig.processes.launches.count == 3)
        }
    }

    @Test func refusedRollbackStopIsNotSentAgain() async throws {
        try await rig(new: "denied") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortStop)
            try rig.offerAndApprove(runner)
            try rig.onStopRequest(target: 1) { workspace in
                _ = try? RecordingControl(dataDirectory: workspace).update { $0.callMode = true }
            }
            #expect(runner.run().phase == .attention)
            let control = rig.control
            _ = try RecordingControl(dataDirectory: rig.workspace).update { $0.callMode = false }
            let sent = try RecordingControl(dataDirectory: rig.workspace).read().updateStop
            #expect(runner.run().phase == .attention)
            #expect(try RecordingControl(dataDirectory: rig.workspace).read().updateStop == sent)
            #expect(control != nil && rig.processes.launches.count == 2)
            #expect(rig.processes.alive.count == 1)
            #expect(try rig.current == rig.new)
        }
    }

    @Test(arguments: ["call", "pause", "revoke", "renew"])
    func recorderRefusesAStopThatBecameUnsafeAfterTheLastCheck(_ change: String) async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner(limits: .shortStop)
            try rig.offerAndApprove(runner)
            let renewed = rig.enrollment(for: 7200)
            try rig.onStopRequest { workspace in
                switch change {
                case "call":
                    _ = try? RecordingControl(dataDirectory: workspace).update {
                        $0.callMode = true
                    }
                case "pause":
                    _ = try? RecordingControl(dataDirectory: workspace).update { $0.paused = true }
                case "renew":
                    _ = writePrivately(
                        renewed,
                        to: workspace.appendingPathComponent(UpdateEnrollment.fileName)
                    )
                default:
                    unlink(workspace.appendingPathComponent(UpdateEnrollment.fileName).path)
                }
            }
            let report = runner.run()
            #expect(report.phase == .attention, "\(report)")
            #expect(rig.quitRequested && rig.processes.alive.count == 1)
            #expect(rig.processes.launches.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func approvalRevokedBeforeTheNextPassNeverStops() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            try rig.offerAndApprove(runner)
            unlink(rig.workspace.appendingPathComponent(UpdateEnrollment.fileName).path)
            let report = runner.run()
            #expect(report.phase == .waiting && report.blockers == [.enrollment])
            #expect(!rig.quitRequested && rig.processes.launches.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func interruptedSwitchResumesFromTheJournalInANewProcess() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let first = rig.runner(steps: 1, limits: .patient)
            try rig.offerAndApprove(first)
            #expect(first.run().phase == .switching)
            let resumed = rig.runner(limits: .patient).run()
            #expect(resumed.phase == .updated, "\(resumed)")
            #expect(try rig.current == rig.new)
            #expect(rig.processes.launches.count == 2 && rig.processes.alive.count == 1)
        }
    }

    @Test(arguments: ["noschema", "schema8"])
    func unknownOrDifferentDatabaseSchemaHoldsBeforeAnyStop(_ mode: String) async throws {
        try await rig(old: mode) { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            let report = runner.run()
            #expect(report.phase == .waiting || report.phase == .unverified, "\(report)")
            #expect(runner.currentOffer() == nil && !rig.quitRequested)
            #expect(rig.processes.alive.count == 1)
        }
    }

    @Test(arguments: ["panic", "impostor"])
    func candidateThatDiesOrClaimsAnotherLaunchIsNotReplayed(_ fault: String) async throws {
        try await rig(new: fault) { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .attention)
            #expect(rig.processes.launches.count == 2)
            #expect(runner.run().phase == .attention)
            #expect(rig.processes.launches.count == 2)
            let keys = try UpdateRunnerKeys.read(in: rig.workspace)
            let journal = try #require(
                try UpdateJournal(directory: rig.workspace, key: keys.journal, assessment: rig.gate)
                    .current()
            )
            if fault == "panic" {
                #expect(journal.transaction.step == .needsAttention && journal.launchIntent == nil)
            } else {
                #expect(journal.transaction.step == .launch && journal.launchIntent == true)
            }
        }
    }

    @Test func tamperedCandidateIsUnverifiedAndTheRecorderKeepsRunning() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            try Data([1]).write(
                to: rig.workspace.appendingPathComponent("pending-update/Alternate.app/Contents/x")
            )
            let report = rig.runner().run()
            #expect(report.phase == .unverified || report.blockers == [.enrollment])
            #expect(rig.runner().currentOffer() == nil)
            #expect(!rig.quitRequested && rig.processes.alive.count == 1)
            #expect(try rig.current == rig.old)
        }
    }

    @Test func appReceiptLeavesTheStatusFileToTheEnrolledRunner() throws {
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
            try Data("{}".utf8).write(to: data.appendingPathComponent(UpdateEnrollment.fileName))
            #expect(preview.inspectAndRecord() == .empty)
            #expect(
                !FileManager.default.fileExists(
                    atPath: data.appendingPathComponent(Report.fileName).path
                )
            )
        }
    }

    @Test func launchRequestKeepsTheEnrolledFolderAndIdentityOnly() {
        let id = UUID()
        let bundle = URL(fileURLWithPath: "/fixture/data/Current.app", isDirectory: true)
        let request = UpdateLaunchRequest(
            bundle: bundle,
            launchID: id,
            workspace: URL(fileURLWithPath: "/fixture/data/", isDirectory: true),
            inheriting: [
                "RECALL_DATA_DIR": "/fixture/elsewhere",
                "RECALL_KEYCHAIN_SERVICE": "fixture.service",
                "RECALL_MODELS_DIR": "/fixture/models", "RECALL_TEST_HOOKS": "1",
                "HOME": "/fixture",
                "RECALL_VIDEO_SEGMENT_SECONDS": "5",
            ]
        )
        #expect(
            request.openArguments == [
                "/usr/bin/open", "-n", "-g",
                "--env", "RECALL_DATA_DIR=/fixture/data",
                "--env", "RECALL_KEYCHAIN_SERVICE=fixture.service",
                "--env", "RECALL_MODELS_DIR=/fixture/models",
                "--env", "RECALL_UPDATE_LAUNCH_ID=\(id.uuidString)",
                "/fixture/data/Current.app",
            ]
        )
        let bare = UpdateLaunchRequest(
            bundle: bundle,
            launchID: id,
            workspace: URL(fileURLWithPath: "/fixture/data", isDirectory: true),
            inheriting: [:]
        )
        #expect(bare.environment.keys.sorted() == ["RECALL_DATA_DIR", "RECALL_UPDATE_LAUNCH_ID"])
    }

    @Test func stopDecisionBindsTheExactEnrollmentAndRole() throws {
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        let folder = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("update-stop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = String(repeating: "a", count: 40)
        let candidate = String(repeating: "b", count: 40)
        let now = Date()
        func enroll(_ revision: String, until: TimeInterval) throws -> UpdateEnrollment {
            let file = folder.appendingPathComponent(UpdateEnrollment.fileName)
            unlink(file.path)
            let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(until))
            let body =
                #"{"activate":true,"notAfter":"\#(stamp)","source":{"digest":"d","revision":"\#(revision)"}}"#
            let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            try #require(fd >= 0)
            try FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(
                contentsOf: Data(body.utf8)
            )
            return try UpdateEnrollment.read(in: folder, at: now)
        }
        let original = try enroll(source, until: 3600)
        let launch = UUID()
        func request(
            _ role: UpdateStopRequest.Role?,
            bound: String? = original.fingerprint,
            at time: Date = now
        ) -> UpdateStopRequest {
            UpdateStopRequest(launchID: launch, requestedAt: time, role: role, enrollment: bound)
        }
        func allows(
            _ request: UpdateStopRequest,
            revision: String? = source,
            enrollment: UpdateEnrollment? = original,
            ready: Bool = true,
            launch: UUID = launch,
            control: RecordingState = RecordingState(),
            writesIdle: Bool = true,
            at time: Date = now
        ) -> Bool {
            UpdateStopGate.allows(
                request,
                launch: launch,
                revision: revision,
                enrollment: enrollment,
                ready: ready,
                control: control,
                writesIdle: writesIdle,
                now: time
            )
        }
        #expect(allows(request(.forward)))
        #expect(!allows(request(.forward), ready: false))
        #expect(allows(request(.rollback), revision: candidate, ready: false))
        #expect(!allows(request(.rollback)))
        #expect(!allows(request(.forward), revision: candidate))
        #expect(!allows(request(nil)))
        #expect(!allows(request(.forward, bound: nil)))
        #expect(!allows(request(.forward, bound: "")))
        #expect(!allows(request(.forward), revision: nil))
        #expect(!allows(request(.forward), enrollment: nil))
        let renewed = try enroll(source, until: 7200)
        #expect(renewed.source == original.source && renewed.fingerprint != original.fingerprint)
        #expect(!allows(request(.forward), enrollment: renewed))
        let moved = try enroll(candidate, until: 3600)
        #expect(!allows(request(.forward), enrollment: moved))
        #expect(!allows(request(.rollback), enrollment: moved))
        #expect(!allows(request(.rollback), revision: candidate, enrollment: moved, ready: false))
        _ = try enroll(source, until: 60)
        #expect(
            (try? UpdateEnrollment.read(in: folder, at: now.addingTimeInterval(61))) == nil
        )
        #expect(!allows(request(.forward), launch: UUID()))
        #expect(
            !allows(request(.forward), at: now.addingTimeInterval(UpdateStopRequest.lifetime + 1))
        )
        #expect(!allows(request(.forward), at: now.addingTimeInterval(-3)))
        var away = RecordingState()
        away.screenAway = true
        for (role, revision, ready) in [
            (UpdateStopRequest.Role.forward, source, true), (.rollback, candidate, false),
        ] {
            let stop = request(role)
            #expect(allows(stop, revision: revision, ready: ready))
            #expect(
                !allows(
                    stop,
                    revision: revision,
                    ready: ready,
                    control: RecordingState(callMode: true)
                )
            )
            #expect(
                !allows(
                    stop,
                    revision: revision,
                    ready: ready,
                    control: RecordingState(paused: true)
                )
            )
            #expect(
                !allows(
                    stop,
                    revision: revision,
                    ready: ready,
                    control: RecordingState(pausedUntil: now.addingTimeInterval(60))
                )
            )
            #expect(!allows(stop, revision: revision, ready: ready, control: .unreadable))
            #expect(!allows(stop, revision: revision, ready: ready, control: away))
            #expect(!allows(stop, revision: revision, ready: ready, writesIdle: false))
        }
    }

    @Test func stopRequestTravelsBesideOrdinaryQuitAndOldControlFilesStillRead() throws {
        var state = RecordingState()
        state.request = AppRequest(kind: .quit, requestedAt: Date(timeIntervalSince1970: 10))
        state.updateStop = UpdateStopRequest(
            launchID: UUID(),
            requestedAt: Date(timeIntervalSince1970: 20),
            role: .forward,
            enrollment: String(repeating: "f", count: 64)
        )
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(RecordingState.self, from: encoded)
        #expect(decoded.request == state.request && decoded.updateStop == state.updateStop)
        let older = try JSONDecoder().decode(
            RecordingState.self,
            from: Data(#"{"paused":false,"callMode":true,"updateStop":{"launchID":7}}"#.utf8)
        )
        #expect(older.callMode && older.updateStop == nil && older.request == nil)
        let unbound = try JSONDecoder().decode(
            RecordingState.self,
            from: Data(
                #"{"updateStop":{"launchID":"00000000-0000-4000-8000-000000000001","requestedAt":0}}"#
                    .utf8
            )
        )
        #expect(unbound.updateStop?.role == nil && unbound.updateStop?.enrollment == nil)
    }

    @Test func ordinaryQuitStillStopsTheRecorder() async throws {
        try await rig { rig in
            _ = try rig.launchOriginal()
            _ = try RecordingControl(dataDirectory: rig.workspace).update {
                $0.request = AppRequest(kind: .quit, requestedAt: Date())
            }
            try waitOnThisThread("the recorder to stop") { rig.processes.alive.isEmpty }
        }
    }

    @Test func statusThatFailsTheFileChecksIsUnknownRatherThanAnError() async throws {
        try await rig { rig in
            let status = AppStatusFile.url(in: rig.workspace)
            let host = UpdateProcessHost(
                workspace: rig.workspace,
                identity: rig.gate.identity,
                platform: rig.platform
            )
            var claim = AppStatus(
                pid: getpid(),
                version: "2",
                accessibilityTrusted: true,
                state: .recording,
                writtenAt: Date()
            )
            claim.launchID = UUID()
            try AppStatusFile.write(claim, in: rig.workspace)
            #expect(try host.observe().status != nil)
            #expect(chmod(status.path, 0o666) == 0)
            let open = try host.observe()
            #expect(open.status == nil && open.runtime == .unknown)
            #expect(chmod(status.path, 0o600) == 0)
            let alias = rig.workspace.appendingPathComponent("status-alias")
            #expect(link(status.path, alias.path) == 0)
            let linked = try host.observe()
            #expect(linked.status == nil && linked.runtime == .unknown)
        }
    }

    @Test func launchIdentityComesFromTheEnvironmentOrIsFresh() {
        let id = UUID()
        #expect(UpdateLaunchID.resolve([UpdateLaunchID.environmentKey: id.uuidString]) == id)
        #expect(UpdateLaunchID.resolve([UpdateLaunchID.environmentKey: "x"]) != id)
        #expect(UpdateLaunchID.resolve([:]) != UpdateLaunchID.resolve([:]))
    }
}
