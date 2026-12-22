import Darwin
import Foundation

package struct UpdateWayBackGuard {
    struct Platform {
        var uptime: () -> TimeInterval
        var pause: () -> Void
        var alive: (Int32) -> Bool
        var running: (String) -> (pid: Int32, start: Date)?
        var installing: () -> Bool
        var status: () -> AppStatus?
        var open: (String) -> Void
        var stop: (Int32, String) -> Bool
        var tell: (String) -> Void
        var now: () -> Date
    }

    let store: UpdateWayBack
    let platform: Platform

    package init(dataDirectory: URL) {
        self.init(
            store: UpdateWayBack(dataDirectory: dataDirectory),
            platform: .live(dataDirectory: dataDirectory)
        )
    }

    init(store: UpdateWayBack, platform: Platform) {
        self.store = store
        self.platform = platform
    }

    static let notRecording =
        "Recall isn’t working after an update, so nothing is being recorded. Your history is still on this Mac. Open Recall to check it. If it doesn’t open, download Recall again and replace the copy in the same folder."

    private enum Ending {
        case dismissed
        case working
        case left(UpdateWayBackWatch.Sight)
        case goBack(stopping: Int32?)
    }

    @discardableResult
    package func run(expecting code: Data) throws -> UpdateWayBack.Result? {
        let record = try store.record()
        guard record.code == code else { throw UpdateWayBack.Failure.changed }
        switch follow(record, while: { (try? store.record()) == record }) {
        case .dismissed:
            if (try? store.record()) == nil { try? store.forgetCopy() }
            return nil
        case .working:
            try? store.forgetCopy()
            return nil
        case .left(let sight):
            try? store.forgetCopy()
            warn(sight)
            return nil
        case .goBack(let pid): return goBack(record, stopping: pid)
        }
    }

    private func follow(
        _ record: UpdateWayBack.Record,
        while watching: () -> Bool
    ) -> Ending {
        var watch = UpdateWayBackWatch(
            version: record.version,
            hadLibrary: record.hadLibrary,
            at: platform.uptime()
        )
        while watching() {
            let sight = sight(record)
            switch watch.next(sight, at: platform.uptime()) {
            case .wait: platform.pause()
            case .open: platform.open(record.app)
            case .finished: return .working
            case .leave: return .left(sight)
            case .goBack(let pid): return .goBack(stopping: pid)
            }
        }
        return .dismissed
    }

    private func warn(_ sight: UpdateWayBackWatch.Sight) {
        guard !sight.ownerAlive, sight.running == nil || sight.health != .starting else { return }
        platform.tell(Self.notRecording)
    }

    func sight(_ record: UpdateWayBack.Record) -> UpdateWayBackWatch.Sight {
        var sight = UpdateWayBackWatch.Sight()
        sight.ownerAlive = platform.alive(record.owner)
        guard !sight.ownerAlive else { return sight }
        sight.installing = platform.installing()
        sight.installed = try? UpdateWayBack.facts(of: URL(fileURLWithPath: record.app)).version
        guard let process = platform.running(record.app) else { return sight }
        sight.running = process.pid
        if let status = platform.status(), status.pid == process.pid,
            status.writtenAt >= process.start.addingTimeInterval(-1)
        {
            sight.health =
                status.databaseOpen == true
                ? .working : status.state == .error ? .noLibrary : .starting
        }
        return sight
    }

    private func goBack(
        _ record: UpdateWayBack.Record,
        stopping pid: Int32?
    ) -> UpdateWayBack.Result {
        let failed =
            (try? UpdateWayBack.facts(of: URL(fileURLWithPath: record.app)).version) ?? "the update"
        var outcome = UpdateWayBack.Result.Outcome.wentBack
        do {
            try store.mayGoBack(record)
            try store.settingsAreReadable(record)
            if let pid, !platform.stop(pid, record.app) {
                throw UpdateWayBack.Failure.unavailable
            }
            try store.goBack(record)
        } catch UpdateWayBack.Failure.historyChanged {
            outcome = .historyChanged
        } catch UpdateWayBack.Failure.settingsChanged {
            outcome = .settingsChanged
        } catch {
            outcome = .couldNotGoBack
        }
        let result = UpdateWayBack.Result(
            outcome: outcome,
            failed: failed,
            version: record.version,
            at: platform.now()
        )
        try? store.finish(result)
        if outcome == .wentBack {
            platform.open(record.app)
            try? store.forgetCopy()
            if case .left(let sight) = follow(record, while: { true }) { warn(sight) }
        } else {
            platform.tell(result.line)
        }
        return result
    }
}

extension UpdateWayBackGuard.Platform {
    static func live(dataDirectory: URL) -> Self {
        Self(
            uptime: { TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000 },
            pause: { Thread.sleep(forTimeInterval: 1) },
            alive: { UpdateProcessProbe.inspect($0) != .gone },
            running: { app in
                let path = app + "/Contents/MacOS/RecallApp"
                for pid in processes() {
                    if case .running(path, let start) = UpdateProcessProbe.inspect(pid) {
                        return (pid, start)
                    }
                }
                return nil
            },
            installing: {
                processes().contains { pid in
                    guard case .running(let path, _) = UpdateProcessProbe.inspect(pid) else {
                        return false
                    }
                    return path.hasSuffix("/Autoupdate")
                        && path.contains("io.github.harsha0912.recall")
                }
            },
            status: { try? AppStatusFile.read(in: dataDirectory) },
            open: { app in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-n", "-g", app]
                try? process.run()
                process.waitUntilExit()
            },
            stop: { pid, app in
                let path = app + "/Contents/MacOS/RecallApp"
                for (signal, tries) in [(SIGTERM, 100), (SIGKILL, 50)] {
                    guard case .running(path, _) = UpdateProcessProbe.inspect(pid) else { break }
                    kill(pid, signal)
                    for _ in 0..<tries where UpdateProcessProbe.inspect(pid) != .gone {
                        usleep(100_000)
                    }
                }
                return UpdateProcessProbe.inspect(pid) == .gone
            },
            tell: { line in
                CFUserNotificationDisplayNotice(
                    0,
                    kCFUserNotificationCautionAlertLevel,
                    nil,
                    nil,
                    nil,
                    "Recall didn’t start after an update" as CFString,
                    line as CFString,
                    nil
                )
            },
            now: Date.init
        )
    }

    private static func processes() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let size = Int32(pids.count * MemoryLayout<Int32>.size)
        let found = proc_listallpids(&pids, size)
        return found > 0 ? pids.prefix(Int(found)).filter { $0 > 0 } : []
    }
}

package enum UpdateGuardLaunch {
    package static func start(command: URL, code: Data) throws {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw UpdateWayBack.Failure.unavailable
        }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw UpdateWayBack.Failure.unavailable
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        )
        for descriptor in 0...2 as ClosedRange<Int32> {
            posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0)
        }
        let words =
            [command.path, "update-guard", code.base64EncodedString()].map { strdup($0) } + [nil]
        defer { words.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, command.path, &actions, &attributes, words, environ) == 0 else {
            throw UpdateWayBack.Failure.unavailable
        }
    }
}
