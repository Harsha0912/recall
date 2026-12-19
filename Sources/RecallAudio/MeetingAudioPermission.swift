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

    @discardableResult
    func renew(_ app: ListedApp, continuing: Bool = false) -> Bool {
        lock.withLock {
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
        guard allows(generation) else { return }
        guard validating() else {
            end(generation: generation)
            return
        }
        try lock.withLock {
            guard allowsLocked(generation) else { return }
            try body()
        }
    }

    func allows(_ generation: Int) -> Bool {
        lock.withLock { allowsLocked(generation) }
    }

    private func allowsLocked(_ generation: Int) -> Bool {
        guard generation == revision else { return false }
        return manual || (app != nil && until.map { now() < $0 } == true)
    }
}
