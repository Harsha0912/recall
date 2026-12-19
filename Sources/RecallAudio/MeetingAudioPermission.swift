import Foundation

final class MeetingAudioPermission: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var app: ListedApp?
    private var until: ContinuousClock.Instant?
    private var manual = true
    private var revision = 0
    static let lifetime: Duration = .milliseconds(2500)

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    func renew(_ app: ListedApp) {
        lock.withLock {
            if !manual, self.app != app || until.map({ now() >= $0 }) ?? true { revision += 1 }
            self.app = app
            until = now() + Self.lifetime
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

    func useManual(_ enabled: Bool) {
        lock.withLock {
            if manual != enabled { revision += 1 }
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

    func withPermission(
        generation: Int,
        validating: () -> Bool,
        _ body: () throws -> Void
    ) rethrows {
        try lock.withLock {
            guard generation == revision,
                manual || (app != nil && until.map { now() < $0 } == true),
                validating()
            else { return }
            try body()
        }
    }

    func allows(_ generation: Int) -> Bool {
        lock.withLock {
            guard generation == revision else { return false }
            return manual || (app != nil && until.map { now() < $0 } == true)
        }
    }
}
