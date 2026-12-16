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
            info.st_nlink == 1, info.st_mode & (ownerOnly ? 0o077 : 0o022) == 0,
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
}

struct UpdateProcessHost {
    enum Failure: Error { case launchUncertain }

    struct Platform {
        let inspect: (Int32) -> UpdateProcessProbe
        let spawn: (URL, UUID) throws -> Void
        let now: () -> Date
        let pause: (TimeInterval) -> Void
    }

    struct Observation {
        let control: RecordingState
        let status: AppStatus?
        let runtime: UpdateTransaction.Runtime
        let started: Date?
    }

    private final class Builds {
        var key: (dev_t, ino_t)?
        var build: UpdateBuild?
    }

    let workspace: URL
    let identity: UpdateIdentity
    let platform: Platform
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

    func observe() throws -> Observation {
        let control = try RecordingControl(dataDirectory: workspace).read()
        let data = try UpdateLocalFile.read(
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
                !status.isStale(now: now, isRunning: { _ in true }),
                let stamp = status.buildStamp, !stamp.verificationOnly
            else { return unknown() }
            let build = try installedBuild()
            guard build.revision == stamp.revision else { return unknown() }
            return Observation(
                control: control,
                status: status,
                runtime: .running(build: build, launchID: launch),
                started: start
            )
        }
    }

    func recorder(
        limits: UpdateRecorder.Limits,
        health: @escaping (Date) -> (search: Bool, mcp: Bool)
    ) -> UpdateRecorder {
        var recorder = UpdateRecorder(
            signalStop: { id in
                guard case .running(_, let running) = try observe().runtime, running == id else {
                    throw UpdateJournal.Failure.ineligible
                }
                let now = platform.now()
                try RecordingControl(dataDirectory: workspace).update {
                    $0.request = AppRequest(kind: .quit, requestedAt: now)
                }
            },
            start: { build, id in
                guard try observe().runtime == .stopped else {
                    throw UpdateJournal.Failure.ineligible
                }
                guard try installedBuild() == build else {
                    throw UpdateTransaction.LaunchFailure.notStarted
                }
                try platform.spawn(installed, id)
            },
            runtime: { try observe().runtime },
            stoppedSource: {
                let seen = try observe()
                guard seen.runtime == .stopped, let launch = seen.status?.launchID,
                    let capture = seen.status?.lastCaptureAt
                else { throw UpdateJournal.Failure.ineligible }
                return (launch, capture)
            },
            probe: { id in
                let seen = try observe()
                guard case .running(_, let running) = seen.runtime, running == id,
                    let started = seen.started, let capture = seen.status?.lastCaptureAt,
                    capture.timeIntervalSince1970 >= started.timeIntervalSince1970.rounded(.down)
                else { return .init(firstCapture: nil, searchPassed: false, mcpPassed: false) }
                let checks = health(capture)
                return .init(
                    firstCapture: capture,
                    searchPassed: checks.search,
                    mcpPassed: checks.mcp
                )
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
            spawn: { bundle, id in
                let pid = try spawn(
                    [
                        "/usr/bin/open", "-n", "-g", "--env",
                        "\(UpdateLaunchID.environmentKey)=\(id.uuidString)", bundle.path,
                    ],
                    environment: ["PATH=/usr/bin:/bin"]
                )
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
