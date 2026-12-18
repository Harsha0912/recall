import Foundation
import RecallCore

public final class BrowserWindowEvents: WindowEventWatch, @unchecked Sendable {
    public static let retryDelays: [Duration] = [
        .milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4),
    ]
    public static let slowRetry = Duration.seconds(30)
    public static let trustCheck = Duration.seconds(5)

    private struct Watch {
        let id = UUID()
        var token: (any BrowserWatchToken)?
        var observing = false
        var attempt = -1
    }

    private let host: any BrowserWatchHost
    private let lock = NSLock()
    private var session = 0
    private var onEvent: (@Sendable () -> Void)?
    private var watches: [Int32: Watch] = [:]
    private var quitDuringScan: Set<Int32>?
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
        lock.withLock { Set(watches.compactMap { $0.value.observing ? $0.key : nil }) }
    }

    public func start(onEvent: @escaping @Sendable () -> Void) {
        stop()
        let current = lock.withLock {
            session += 1
            self.onEvent = onEvent
            return session
        }
        let observer = host.observeBrowsers(
            launched: { [weak self] in self?.begin($0, session: current, launched: true) },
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
                watches = [:]
                quitDuringScan = nil
                browsers = nil
                trustTimer = nil
                watchesWindows = false
            }
            return watches.values.compactMap(\.token)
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
            quitDuringScan = []
            return true
        }
        guard kept else { return }
        for processID in host.runningBrowsers() {
            begin(processID, session: current, launched: false)
        }
        lock.withLock {
            if current == session { quitDuringScan = nil }
        }
    }

    private func begin(_ processID: Int32, session current: Int, launched: Bool) {
        let registration = Watch()
        let start = lock.withLock { () -> (handler: @Sendable () -> Void, old: Watch?)? in
            guard current == session, let onEvent else { return nil }
            if !launched, watches[processID] != nil || quitDuringScan?.contains(processID) == true {
                return nil
            }
            let old = watchesWindows ? watches.updateValue(registration, forKey: processID) : nil
            return (onEvent, old)
        }
        guard let start else { return }
        if launched { start.handler() }
        start.old?.token?.cancel()
        watch(processID, attempt: 0, id: registration.id)
    }

    private func quit(_ processID: Int32, session current: Int) {
        let old = lock.withLock { () -> Watch? in
            guard current == session else { return nil }
            quitDuringScan?.insert(processID)
            return watches.removeValue(forKey: processID)
        }
        old?.token?.cancel()
    }

    private func watch(_ processID: Int32, attempt: Int, id: UUID) {
        guard let handler = lock.withLock({ watches[processID]?.id == id ? onEvent : nil }) else {
            return
        }
        let observer = host.watchWindowsCreated(processID: processID, onEvent: handler)
        let token: any BrowserWatchToken
        if let observer {
            token = observer
        } else {
            guard lock.withLock({ watches[processID]?.id == id }) else { return }
            let delay =
                attempt < Self.retryDelays.count ? Self.retryDelays[attempt] : Self.slowRetry
            token = host.schedule(after: delay) { [weak self] in
                self?.watch(processID, attempt: attempt + 1, id: id)
            }
        }
        let unused = lock.withLock { () -> (any BrowserWatchToken)? in
            guard var entry = watches[processID], entry.id == id, entry.attempt < attempt else {
                return token
            }
            let old = entry.token
            entry.token = token
            entry.observing = observer != nil
            entry.attempt = attempt
            watches[processID] = entry
            return old
        }
        unused?.cancel()
    }
}
