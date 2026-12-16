import CryptoKit
import Darwin
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private typealias Report = UpdateAutomationReport

private let recorderSource = #"""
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

    static void publish(const char *launch, const char *revision, time_t capture, int ready) {
        char now[32], captured[32], path[PATH_MAX], scratch[PATH_MAX], body[2048];
        stamp(now, time(NULL));
        stamp(captured, capture);
        snprintf(body, sizeof body,
            "{\"pid\":%d,\"version\":\"2\",\"accessibilityTrusted\":true,"
            "\"state\":\"recording\",\"writtenAt\":\"%s\",\"revision\":\"%s\","
            "\"launchID\":\"%s\",\"updateReady\":%s%s%s%s}",
            getpid(), now, revision, launch, ready ? "true" : "false",
            capture ? ",\"lastCaptureAt\":\"" : "", capture ? captured : "", capture ? "\"" : "");
        snprintf(path, sizeof path, "%s/app-status.json", data);
        snprintf(scratch, sizeof scratch, "%s/.app-status-%d", data, getpid());
        int fd = open(scratch, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd < 0) return;
        write(fd, body, strlen(body));
        close(fd);
        rename(scratch, path);
    }

    int main(int argc, char **argv) {
        char mode[64], revision[64], path[PATH_MAX], control[PATH_MAX];
        static char initial[16384], current[16384];
        if (!realpath(argv[0], root)) return 2;
        up(root, 3);
        strcpy(data, root);
        up(data, 1);
        snprintf(path, sizeof path, "%s/Contents/Resources/mode", root);
        slurp(path, mode, sizeof mode);
        snprintf(path, sizeof path, "%s/Contents/Resources/revision", root);
        slurp(path, revision, sizeof revision);
        const char *launch = getenv("RECALL_UPDATE_LAUNCH_ID");
        if (!launch) launch = "00000000-0000-4000-8000-000000000000";
        if (!strcmp(mode, "panic")) return 3;
        if (!strcmp(mode, "impostor")) launch = "00000000-0000-4000-8000-0000000000ff";
        snprintf(control, sizeof control, "%s/control.json", data);
        slurp(control, initial, sizeof initial);
        struct timeval begin, now;
        gettimeofday(&begin, NULL);
        time_t capture = 0;
        for (;;) {
            gettimeofday(&now, NULL);
            double elapsed = (now.tv_sec - begin.tv_sec) + (now.tv_usec - begin.tv_usec) / 1e6;
            if (!capture && strcmp(mode, "silent") && elapsed >= 1.5) capture = now.tv_sec;
            publish(launch, revision, capture, strcmp(mode, "busy") != 0);
            slurp(control, current, sizeof current);
            if (strcmp(current, initial) && strstr(current, "\"quit\"") && strcmp(mode, "stubborn"))
                return 0;
            usleep(100000);
        }
    }
    """#

private let recorderBinary: Result<URL, any Error> = Result {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("update-runner-fixture-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appendingPathComponent("recorder.c")
    let binary = folder.appendingPathComponent("recorder")
    try Data(recorderSource.utf8).write(to: source)
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    compiler.arguments = ["clang", "-arch", "arm64", "-O1", "-o", binary.path, source.path]
    try compiler.run()
    compiler.waitUntilExit()
    guard compiler.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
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

    func spawn(_ bundle: URL, _ id: UUID) throws {
        let executable = bundle.appendingPathComponent("Contents/MacOS/RecallApp").path
        let pid = try UpdateProcessHost.Platform.spawn(
            [executable],
            environment: ["\(UpdateLaunchID.environmentKey)=\(id.uuidString)"]
        )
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
        let deadline = Date().addingTimeInterval(5)
        while !alive.isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Report?
    var value: Report? { lock.withLock { stored } }
    func set(_ report: Report) { lock.withLock { stored = report } }
}

private final class Checks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var searches: Int { lock.withLock { count } }
    func searched() { lock.withLock { count += 1 } }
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

    func runner(placed: Bool = true, probes: Bool = true) -> UpdateRunner {
        let checks = self.checks
        var runner = UpdateRunner(
            workspace: workspace,
            placed: placed,
            assessment: gate,
            platform: platform,
            probes: probes
                ? .init(
                    search: { _ in
                        checks.searched(); return true
                    },
                    mcp: { true }
                )
                : nil
        )
        runner.limits = .init(stop: 5, launch: 4, health: 5, poll: 0.1)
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
        (try? RecordingControl(dataDirectory: workspace).read().request?.kind) == .quit
    }

    func enroll(_ source: UpdateBuild? = nil, for duration: TimeInterval = 3600) throws {
        let build = source ?? old
        let body = """
            {"activate":true,"notAfter":"\(ISO8601DateFormatter().string(from: Date().addingTimeInterval(duration)))",\
            "source":{"digest":"\(build.digest)","revision":"\(build.revision)"}}
            """
        try write(Data(body.utf8), to: workspace.appendingPathComponent(UpdateEnrollment.fileName))
    }

    func key() throws {
        let folder = workspace.appendingPathComponent("update-session", isDirectory: true)
        if mkdir(folder.path, 0o700) != 0 { try #require(errno == EEXIST) }
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try write(bytes, to: folder.appendingPathComponent("runner-key"))
    }

    func write(_ data: Data, to url: URL) throws {
        unlink(url.path)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    func launchOriginal() throws -> UUID {
        let id = UUID()
        try processes.spawn(installed, id)
        try waitFor { status?.launchID == id && status?.lastCaptureAt != nil }
        return id
    }

    func waitFor(_ limit: TimeInterval = 8, _ done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(limit)
        while !done() {
            try #require(Date() < deadline)
            Thread.sleep(forTimeInterval: 0.05)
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

private func rig(
    old oldMode: String = "normal",
    new newMode: String = "normal",
    _ body: (Rig) throws -> Void
)
    throws
{
    let binary = try recorderBinary.get()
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
    @Test func staysLockedUntilEveryOperatorPrerequisiteHolds() throws {
        try rig { rig in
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

    @Test func switchesTheRealProcessOnlyAfterTheExactOfferIsApproved() throws {
        try rig { rig in
            let original = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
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

    @Test func callModeHoldsTheSwitchWithoutStoppingTheRecorder() throws {
        try rig { rig in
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

    @Test func busyRecorderCannotBeApproved() throws {
        try rig(old: "busy") { rig in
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

    @Test func statusNamingAnotherProcessIsNeverTrusted() throws {
        try rig { rig in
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
            try AppStatusFile.write(claim, in: rig.workspace)
            let report = rig.runner().run()
            #expect(report.phase == .waiting && report.wait == .ineligible, "\(report)")
            #expect(report.running == nil && rig.runner().currentOffer() == nil)
            #expect(!rig.quitRequested && rig.processes.launches.isEmpty)
        }
    }

    @Test func oneCommandHoldsTheOfferUntilASeparateApprovalArrives() throws {
        try rig { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            let result = Box()
            Thread.detachNewThread { result.set(runner.run(window: 60, every: 0.1)) }
            try rig.waitFor { rig.runner().currentOffer() != nil }
            #expect(rig.runner().run().wait == .busy)
            let offer = try #require(rig.runner().currentOffer())
            _ = try rig.runner().approve(offer: offer.id)
            try rig.waitFor(60) { result.value != nil }
            #expect(result.value?.phase == .updated, "\(String(describing: result.value))")
            #expect(try rig.current == rig.new)
        }
    }

    @Test func stopThatNeverFinishesNeedsAttentionAndIsNotRepeated() throws {
        try rig(old: "stubborn") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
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

    @Test func candidateThatNeverCapturesRollsBackToTheOriginalProcess() throws {
        try rig(new: "silent") { rig in
            _ = try rig.launchOriginal()
            try rig.key()
            try rig.enroll()
            let runner = rig.runner()
            try rig.offerAndApprove(runner)
            let report = runner.run()
            #expect(report.phase == .rolledBack)
            #expect(report.running == String(rig.old.revision.prefix(12)))
            #expect(report.recovery?.restored == true)
            #expect(try rig.current == rig.old)
            #expect(rig.processes.launches.count == 3 && rig.processes.alive.count == 1)
            #expect(rig.status?.launchID == rig.processes.launches.last)
        }
    }

    @Test(arguments: ["panic", "impostor"])
    func candidateThatDiesOrClaimsAnotherLaunchIsNotReplayed(_ fault: String) throws {
        try rig(new: fault) { rig in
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

    @Test func tamperedCandidateIsUnverifiedAndTheRecorderKeepsRunning() throws {
        try rig { rig in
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

    @Test func launchIdentityComesFromTheEnvironmentOrIsFresh() {
        let id = UUID()
        #expect(UpdateLaunchID.resolve([UpdateLaunchID.environmentKey: id.uuidString]) == id)
        #expect(UpdateLaunchID.resolve([UpdateLaunchID.environmentKey: "x"]) != id)
        #expect(UpdateLaunchID.resolve([:]) != UpdateLaunchID.resolve([:]))
    }
}
