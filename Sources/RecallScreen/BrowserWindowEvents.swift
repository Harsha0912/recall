import Foundation
import RecallCore

public final class BrowserWindowEvents: WindowEventWatch, @unchecked Sendable {
    public static let retryDelays: [Duration] = [
        .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4),
    ]
    public static let slowRetry = Duration.seconds(30)
    public static let trustCheck = Duration.seconds(5)

    private let host: any BrowserWatchHost
    private let lock = NSLock()
    private var session = 0
    private var onEvent: (@Sendable (Int32) -> Void)?
    private var watched: [Int32: any BrowserWatchToken] = [:]
    private var retries: [Int32: any BrowserWatchToken] = [:]
    private var browsers: (any BrowserWatchToken)?
    private var trustTimer: (any BrowserWatchToken)?
    private var watchesWindows = false

    public init(host: any BrowserWatchHost = LiveBrowserWatchHost()) {
        self.host = host
    }

    deinit {
        stop()
    }

    public var watchedProcessIDs: Set<Int32> {
        lock.withLock { Set(watched.keys) }
    }

    public func start(onEvent: @escaping @Sendable () -> Void) {
        start(onWindowOf: { _ in onEvent() })
    }

    public func start(onWindowOf onEvent: @escaping @Sendable (Int32) -> Void) {
        stop()
        let current = lock.withLock {
            session += 1
            self.onEvent = onEvent
            return session
        }
        let observer = host.observeBrowsers(
            launched: { [weak self] in self?.launched($0, session: current) },
            quit: { [weak self] in self?.quit($0, session: current) }
        )
        let kept = lock.withLock {
            guard current == session else { return false }
            browsers = observer
            return true
        }
        guard kept else {
            observer.cancel()
            return
        }
        installWhenTrusted(session: current)
    }

    public func stop() {
        let tokens = lock.withLock {
            defer {
                session += 1
                onEvent = nil
                watched = [:]
                retries = [:]
                browsers = nil
                trustTimer = nil
                watchesWindows = false
            }
            return Array(watched.values) + Array(retries.values)
                + [browsers, trustTimer].compactMap { $0 }
        }
        for token in tokens {
            token.cancel()
        }
    }

    private func installWhenTrusted(session current: Int) {
        guard host.isTrusted else {
            let timer = host.schedule(after: Self.trustCheck) { [weak self] in
                self?.installWhenTrusted(session: current)
            }
            let kept = lock.withLock {
                guard current == session else { return false }
                trustTimer = timer
                return true
            }
            if !kept { timer.cancel() }
            return
        }
        let kept = lock.withLock {
            guard current == session else { return false }
            trustTimer = nil
            watchesWindows = true
            return true
        }
        guard kept else { return }
        for processID in host.runningBrowsers() {
            watch(processID, attempt: 0, session: current)
        }
    }

    private func launched(_ processID: Int32, session current: Int) {
        let (handler, watches) = lock.withLock { () -> ((@Sendable (Int32) -> Void)?, Bool) in
            current == session ? (onEvent, watchesWindows) : (nil, false)
        }
        guard let handler else { return }
        handler(processID)
        guard watches else { return }
        forget(processID, session: current)
        watch(processID, attempt: 0, session: current)
    }

    private func quit(_ processID: Int32, session current: Int) {
        forget(processID, session: current)
    }

    private func forget(_ processID: Int32, session current: Int) {
        let tokens = lock.withLock { () -> [any BrowserWatchToken] in
            guard current == session else { return [] }
            defer {
                watched[processID] = nil
                retries[processID] = nil
            }
            return [watched[processID], retries[processID]].compactMap { $0 }
        }
        for token in tokens {
            token.cancel()
        }
    }

    private func watch(_ processID: Int32, attempt: Int, session current: Int) {
        guard let onEvent = lock.withLock({ current == session ? onEvent : nil }) else { return }
        let created = host.watchWindowsCreated(processID: processID) { onEvent(processID) }
        guard let token = created else {
            retry(processID, attempt: attempt, session: current)
            return
        }
        let replaced = lock.withLock { () -> [any BrowserWatchToken]? in
            guard current == session else { return nil }
            defer {
                watched[processID] = token
                retries[processID] = nil
            }
            return [watched[processID], retries[processID]].compactMap { $0 }
        }
        guard let replaced else {
            token.cancel()
            return
        }
        for old in replaced {
            old.cancel()
        }
    }

    private func retry(_ processID: Int32, attempt: Int, session current: Int) {
        let delay =
            attempt < Self.retryDelays.count ? Self.retryDelays[attempt] : Self.slowRetry
        let timer = host.schedule(after: delay) { [weak self] in
            self?.watch(processID, attempt: attempt + 1, session: current)
        }
        let replaced = lock.withLock { () -> (any BrowserWatchToken)?? in
            guard current == session else { return nil }
            defer { retries[processID] = timer }
            return .some(retries[processID])
        }
        guard let replaced else {
            timer.cancel()
            return
        }
        replaced?.cancel()
    }
}
