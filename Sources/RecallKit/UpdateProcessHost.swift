import Darwin
import Foundation
import RecallCore

package enum UpdateLaunchID {
    package static let environmentKey = "RECALL_UPDATE_LAUNCH_ID"
    package static let current = resolve(ProcessInfo.processInfo.environment)

    static func resolve(_ environment: [String: String]) -> UUID {
        environment[environmentKey].flatMap(UUID.init(uuidString:)) ?? UUID()
    }
}

enum UpdateLocalFile {
    static func read(_ url: URL, limit: Int, ownerOnly: Bool) throws -> Data? {
        guard url.isFileURL, !url.path.utf8.contains(0) else {
            throw UpdateJournal.Failure.unavailable
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw UpdateJournal.Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink <= 1, info.st_mode & (ownerOnly ? 0o077 : 0o022) == 0,
            info.st_size > 0, info.st_size <= limit,
            let data = try file.read(upToCount: limit + 1), data.count == info.st_size
        else { throw UpdateJournal.Failure.unavailable }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

enum UpdateProcessProbe: Equatable {
    case gone
    case running(path: String, start: Date)
    case unknown

    var start: Date? {
        if case .running(_, let start) = self { start } else { nil }
    }

    static func inspect(_ pid: Int32) -> UpdateProcessProbe {
        guard pid > 0 else { return .unknown }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return kill(pid, 0) != 0 && errno == ESRCH ? .gone : .unknown
        }
        if info.pbi_status == SZOMB { return .gone }
        guard info.pbi_uid == geteuid() else { return .unknown }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return .unknown }
        let start =
            Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return .running(path: String(cString: buffer), start: Date(timeIntervalSince1970: start))
    }

    static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return nil
        }
        return Int32(bitPattern: info.pbi_ppid)
    }
}

package enum UpdateStopGate {
    package static func allows(
        _ request: UpdateStopRequest,
        launch: UUID,
        revision: String?,
        enrollment: UpdateEnrollment?,
        ready: Bool,
        control: RecordingState,
        writesIdle: Bool,
        now: Date
    ) -> Bool {
        guard let role = request.role, let bound = request.enrollment, let enrollment,
            !bound.isEmpty, enrollment.fingerprint == bound, let revision, !revision.isEmpty
        else { return false }
        let expected: UpdateStopRequest.Role =
            revision == enrollment.source.revision ? .forward : .rollback
        let age = now.timeIntervalSince(request.requestedAt)
        return role == expected && (role == .rollback || ready) && request.launchID == launch
            && age.isFinite && age >= -2 && age <= UpdateStopRequest.lifetime && writesIdle
            && !control.paused && control.pausedUntil == nil && !control.callMode
            && control.recordsScreen
    }
}

struct UpdateLaunchRequest: Equatable {
    static let inherited = ["RECALL_KEYCHAIN_SERVICE", "RECALL_MODELS_DIR"]

    let bundle: URL
    let environment: [String: String]

    init(
        bundle: URL,
        launchID: UUID,
        workspace: URL,
        inheriting environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.bundle = bundle
        var values = environment.filter { Self.inherited.contains($0.key) && !$0.value.isEmpty }
        values[DataDirectory.environmentKey] = workspace.standardizedFileURL.path
        values[UpdateLaunchID.environmentKey] = launchID.uuidString
        self.environment = values
    }

    var pairs: [String] { environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } }

    var openArguments: [String] {
        ["/usr/bin/open", "-n", "-g"] + pairs.flatMap { ["--env", $0] } + [bundle.path]
    }
}

struct UpdateProcessHost {
    enum Failure: Error { case launchUncertain }

    typealias Check = UpdateRunner.Check

    struct Platform {
        let inspect: (Int32) -> UpdateProcessProbe
        let spawn: (UpdateLaunchRequest) throws -> Void
        let now: () -> Date
        let pause: (TimeInterval) -> Void
    }

    struct Observation {
        let control: RecordingState
        let status: AppStatus?
        let runtime: UpdateTransaction.Runtime
        let started: Date?
        var fresh = false
    }

    private final class Builds {
        var key: (dev_t, ino_t)?
        var build: UpdateBuild?
    }

    let workspace: URL
    let identity: UpdateIdentity
    let platform: Platform
    var freshness: TimeInterval = 4 * AppStatus.heartbeat
    private let builds = Builds()

    init(workspace: URL, identity: UpdateIdentity, platform: Platform) {
        self.workspace = workspace
        self.identity = identity
        self.platform = platform
    }

    var installed: URL { workspace.appendingPathComponent("Current.app", isDirectory: true) }

    private var executable: String? {
        let path = installed.appendingPathComponent("Contents/MacOS/RecallApp").path
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func installedBuild() throws -> UpdateBuild {
        var info = stat()
        guard lstat(installed.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw UpdateJournal.Failure.unavailable
        }
        if let key = builds.key, key == (info.st_dev, info.st_ino), let build = builds.build {
            return build
        }
        let build = try identity.inspect(bundle: installed)
        builds.key = (info.st_dev, info.st_ino)
        builds.build = build
        return build
    }

    func recordingReady(_ seen: Observation) -> Bool {
        guard case .running = seen.runtime, seen.fresh, let status = seen.status else {
            return false
        }
        return status.updateReady == true && status.state == .recording
    }

    func stoppable(_ seen: Observation) -> Bool {
        guard recordingReady(seen), let saved = seen.status?.lastSavedAt,
            let started = seen.started
        else { return false }
        return saved.timeIntervalSince1970 >= started.timeIntervalSince1970.rounded(.down)
    }

    func observe() throws -> Observation {
        let control = try RecordingControl(dataDirectory: workspace).read()
        let data = try? UpdateLocalFile.read(
            AppStatusFile.url(in: workspace),
            limit: 64 * 1024,
            ownerOnly: false
        )
        guard let data, let status = try? UpdateLocalFile.decode(AppStatus.self, data) else {
            return Observation(control: control, status: nil, runtime: .unknown, started: nil)
        }
        func unknown() -> Observation {
            Observation(control: control, status: status, runtime: .unknown, started: nil)
        }
        switch platform.inspect(status.pid) {
        case .gone:
            return Observation(control: control, status: status, runtime: .stopped, started: nil)
        case .unknown:
            return unknown()
        case .running(let path, let start):
            let now = platform.now()
            guard path == executable, let launch = status.launchID,
                start.timeIntervalSince1970.rounded(.down)
                    <= status.writtenAt.timeIntervalSince1970,
                status.writtenAt <= now.addingTimeInterval(2),
                let stamp = status.buildStamp, !stamp.verificationOnly
            else { return unknown() }
            let build = try installedBuild()
            guard build.revision == stamp.revision else { return unknown() }
            return Observation(
                control: control,
                status: status,
                runtime: .running(build: build, launchID: launch),
                started: start,
                fresh: now.timeIntervalSince(status.writtenAt) <= freshness
            )
        }
    }

    private func health(
        _ id: UUID,
        limits: UpdateRecorder.Limits,
        enrollment: () -> UpdateEnrollment?,
        search: (Date) -> Check,
        mcp: () -> Check
    ) throws -> UpdateRecorder.Probe {
        let none = UpdateRecorder.Probe(firstCapture: nil, searchPassed: false, mcpPassed: false)
        let seen = try observe()
        let now = platform.now()
        guard case .running(let build, let running) = seen.runtime, running == id,
            let started = seen.started, let status = seen.status
        else {
            if case .running = seen.runtime { throw UpdateJournal.Failure.ineligible }
            return none
        }
        let age = now.timeIntervalSince(started)
        let floor = started.timeIntervalSince1970.rounded(.down)
        if let saved = status.lastSavedAt, saved.timeIntervalSince1970 >= floor, saved <= now {
            let found = search(saved)
            let answered = found == .passed ? mcp() : .pending
            if found == .passed && answered == .passed {
                return .init(firstCapture: saved, searchPassed: true, mcpPassed: true)
            }
            if found == .failed || answered == .failed {
                return .init(
                    firstCapture: saved,
                    searchPassed: found == .passed,
                    mcpPassed: false
                )
            }
        } else if age >= limits.grace,
            status.state == .error || status.state == .needsPermission
        {
            var verdict = none
            verdict.failed =
                status.state == .error && status.databaseSchema == nil && status.sources == nil
                && enrollment()?.admits(build) == false
            return verdict
        }
        if status.lastSavedAt == nil, status.state == .starting, status.message == nil,
            age >= limits.health
        {
            return none
        }
        guard age.isFinite, age < limits.health else { throw UpdateJournal.Failure.ineligible }
        return none
    }

    func recorder(
        limits: UpdateRecorder.Limits,
        enrollment: @escaping () -> UpdateEnrollment?,
        search: @escaping (Date) -> Check,
        mcp: @escaping () -> Check
    ) -> UpdateRecorder {
        var recorder = UpdateRecorder(
            signalStop: { id in
                let seen = try observe()
                let now = platform.now()
                guard case .running(let build, let running) = seen.runtime, running == id,
                    let current = enrollment()
                else { throw UpdateJournal.Failure.ineligible }
                let request = UpdateStopRequest(
                    launchID: id,
                    requestedAt: now,
                    role: current.admits(build) ? .forward : .rollback,
                    enrollment: current.fingerprint
                )
                guard
                    UpdateStopGate.allows(
                        request,
                        launch: id,
                        revision: build.revision,
                        enrollment: current,
                        ready: stoppable(seen),
                        control: seen.control,
                        writesIdle: true,
                        now: now
                    )
                else { throw UpdateJournal.Failure.ineligible }
                try RecordingControl(dataDirectory: workspace).update { $0.updateStop = request }
            },
            start: { build, id in
                guard try observe().runtime == .stopped else {
                    throw UpdateJournal.Failure.ineligible
                }
                guard try installedBuild() == build else {
                    throw UpdateTransaction.LaunchFailure.notStarted
                }
                try platform.spawn(
                    UpdateLaunchRequest(bundle: installed, launchID: id, workspace: workspace)
                )
            },
            runtime: { try observe().runtime },
            stoppedSource: {
                let seen = try observe()
                guard seen.runtime == .stopped, let launch = seen.status?.launchID,
                    let capture = seen.status?.lastSavedAt
                else { throw UpdateJournal.Failure.ineligible }
                return (launch, capture)
            },
            probe: { id in
                try health(id, limits: limits, enrollment: enrollment, search: search, mcp: mcp)
            },
            now: platform.now,
            pause: platform.pause
        )
        recorder.limits = limits
        return recorder
    }
}

extension UpdateProcessHost.Platform {
    static var production: UpdateProcessHost.Platform {
        UpdateProcessHost.Platform(
            inspect: UpdateProcessProbe.inspect,
            spawn: { request in
                let pid = try spawn(request.openArguments, environment: ["PATH=/usr/bin:/bin"])
                var status: Int32 = 0
                guard waitpid(pid, &status, 0) == pid, status & 0x7f == 0, (status >> 8) & 0xff == 0
                else { throw UpdateProcessHost.Failure.launchUncertain }
            },
            now: Date.init,
            pause: { Thread.sleep(forTimeInterval: $0) }
        )
    }

    static func spawn(_ arguments: [String], environment: [String]) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw UpdateTransaction.LaunchFailure.notStarted
        }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw UpdateTransaction.LaunchFailure.notStarted
        }
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid = pid_t()
        guard posix_spawn(&pid, arguments[0], nil, &attributes, argv, envp) == 0 else {
            throw UpdateTransaction.LaunchFailure.notStarted
        }
        return pid
    }
}
