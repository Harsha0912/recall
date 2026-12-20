import Foundation

final class MeetingAudioPermission: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var app: ListedApp?
    private var until: ContinuousClock.Instant?
    private var manual = true
    private var suspended = false
    private var drainingManual: Int?
    private var revision = 0
    static let lifetime: Duration = .milliseconds(2500)

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    @discardableResult
    func renew(_ app: ListedApp, continuing: Bool = false) -> Bool {
        lock.withLock {
            guard !suspended else { return false }
            let instant = now()
            let current = self.app == app && until.map({ instant < $0 }) == true
            if continuing && (manual || !current) { return false }
            if !manual && !current { revision += 1 }
            self.app = app
            until = instant + Self.lifetime
            return true
        }
    }

    func end(generation: Int? = nil) {
        lock.withLock {
            if let generation, manual || revision != generation { return }
            if !manual, app != nil { revision += 1 }
            app = nil
            until = nil
        }
    }

    func setSuspended(_ suspended: Bool, discarding: Bool) {
        lock.withLock {
            if suspended && !self.suspended {
                revision += 1
                app = nil
                until = nil
            }
            if discarding { drainingManual = nil }
            self.suspended = suspended
        }
    }

    func beginBuffering(generation: Int) {
        lock.withLock {
            guard manual, !suspended, generation == revision else { return }
            drainingManual = generation
        }
    }

    func endBuffering(generation: Int) {
        lock.withLock {
            if drainingManual == generation { drainingManual = nil }
        }
    }

    func discardManualBuffer(generation: Int) {
        lock.withLock {
            guard manual, drainingManual == generation else { return }
            drainingManual = nil
            if revision == generation {
                revision += 1
                app = nil
                until = nil
            }
        }
    }

    func allowsManualTail(_ generation: Int) -> Bool {
        lock.withLock { drainingManual == generation }
    }

    func useManual(_ enabled: Bool) {
        lock.withLock {
            if manual != enabled {
                drainingManual = nil
                revision += 1
            }
            manual = enabled
        }
    }

    var generation: Int { lock.withLock { revision } }
    var isManual: Bool { lock.withLock { manual } }
    var remaining: Duration? {
        lock.withLock {
            guard let until else { return nil }
            let remaining = until - now()
            return remaining > .zero ? remaining : nil
        }
    }

    var approvedApp: ListedApp? {
        lock.withLock {
            guard let until, now() < until else { return nil }
            return app
        }
    }

    func allows(_ generation: Int) -> Bool {
        lock.withLock {
            guard !suspended, generation == revision else { return false }
            return manual || (app != nil && until.map { now() < $0 } == true)
        }
    }
}
