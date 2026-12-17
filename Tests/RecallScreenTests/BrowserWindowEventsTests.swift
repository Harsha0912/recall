import Foundation
import RecallScreen
import Testing

private final class FakeToken: BrowserWatchToken, @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false

    var cancelled: Bool { lock.withLock { isCancelled } }

    func cancel() {
        lock.withLock { isCancelled = true }
    }
}

private final class FakeBrowserWatchHost: BrowserWatchHost, @unchecked Sendable {
    struct Timer {
        let delay: Duration
        let work: @Sendable () -> Void
        let token: FakeToken
    }

    private let lock = NSLock()
    private var trusted: Bool
    private var running: [Int32]
    private var failuresLeft: [Int32: Int] = [:]
    private var windowWatches: [Int32: (token: FakeToken, onEvent: @Sendable () -> Void)] = [:]
    private var attempts: [Int32: Int] = [:]
    private var nextWatch: (@Sendable () -> Void)?
    private var timers: [Timer] = []
    private let immediateFirstTimer: Bool
    private var launched: (@Sendable (Int32) -> Void)?
    private var quit: (@Sendable (Int32) -> Void)?

    init(trusted: Bool = true, running: [Int32] = [], immediateFirstTimer: Bool = false) {
        self.trusted = trusted
        self.running = running
        self.immediateFirstTimer = immediateFirstTimer
    }

    var isTrusted: Bool {
        get { lock.withLock { trusted } }
        set { lock.withLock { trusted = newValue } }
    }

    func failWatches(of processID: Int32, times: Int) {
        lock.withLock { failuresLeft[processID] = times }
    }

    func attemptCount(_ processID: Int32) -> Int {
        lock.withLock { attempts[processID] ?? 0 }
    }

    var pendingDelays: [Duration] {
        lock.withLock { timers.filter { !$0.token.cancelled }.map(\.delay) }
    }

    func runningBrowsers() -> [Int32] {
        lock.withLock { running }
    }

    func observeBrowsers(
        launched: @escaping @Sendable (Int32) -> Void,
        quit: @escaping @Sendable (Int32) -> Void
    ) -> any BrowserWatchToken {
        lock.withLock {
            self.launched = launched
            self.quit = quit
        }
        return FakeToken()
    }

    func duringNextWatch(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { nextWatch = action }
    }

    func watchWindowsCreated(processID: Int32, onEvent: @escaping @Sendable () -> Void)
        -> (any BrowserWatchToken)?
    {
        var action: (@Sendable () -> Void)?
        let result = lock.withLock { () -> FakeToken? in
            action = nextWatch
            nextWatch = nil
            attempts[processID, default: 0] += 1
            if let left = failuresLeft[processID], left > 0 {
                failuresLeft[processID] = left - 1
                return nil
            }
            let token = FakeToken()
            windowWatches[processID] = (token, onEvent)
            return token
        }
        action?()
        return result
    }

    func schedule(after delay: Duration, _ work: @escaping @Sendable () -> Void)
        -> any BrowserWatchToken
    {
        let token = FakeToken()
        let fire = lock.withLock {
            timers.append(Timer(delay: delay, work: work, token: token))
            return immediateFirstTimer && timers.count == 1
        }
        if fire { work() }
        return token
    }

    func fireNextTimer() {
        let next = lock.withLock { () -> Timer? in
            guard let index = timers.firstIndex(where: { !$0.token.cancelled }) else {
                return nil
            }
            return timers.remove(at: index)
        }
        next?.work()
    }

    func launch(_ processID: Int32) {
        let handler = lock.withLock {
            running.append(processID)
            return launched
        }
        handler?(processID)
    }

    func terminate(_ processID: Int32) {
        let handler = lock.withLock {
            running.removeAll { $0 == processID }
            return quit
        }
        handler?(processID)
    }

    func createWindow(in processID: Int32) {
        let watch = lock.withLock { windowWatches[processID] }
        guard let watch, !watch.token.cancelled else { return }
        watch.onEvent()
    }
}

private final class EventCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add() {
        lock.withLock { count += 1 }
    }
}

@Test func aLaunchWhoseObserverCannotBeCreatedStillFiresTheEvent() {
    let host = FakeBrowserWatchHost()
    host.failWatches(of: 42, times: 10)
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }

    host.launch(42)

    #expect(count.value == 1)
    #expect(events.watchedProcessIDs.isEmpty)
    events.stop()
}

@Test func aFailedWatchIsRetriedWithBackoffAndSucceedsLater() {
    let host = FakeBrowserWatchHost(running: [7])
    host.failWatches(of: 7, times: 2)
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }

    #expect(host.pendingDelays == [BrowserWindowEvents.retryDelays[0]])
    host.fireNextTimer()
    #expect(host.pendingDelays == [BrowserWindowEvents.retryDelays[1]])
    host.fireNextTimer()
    host.createWindow(in: 7)

    #expect(host.attemptCount(7) == 3)
    #expect(events.watchedProcessIDs == [7])
    #expect(host.pendingDelays.isEmpty)
    #expect(count.value == 1)
    events.stop()
}

@Test func aWatchThatKeepsFailingFallsBackToTheSlowRetry() {
    let host = FakeBrowserWatchHost(running: [7])
    host.failWatches(of: 7, times: 100)
    let events = BrowserWindowEvents(host: host)
    events.start {}

    for _ in BrowserWindowEvents.retryDelays {
        host.fireNextTimer()
    }

    #expect(host.pendingDelays == [BrowserWindowEvents.slowRetry])
    events.stop()
    #expect(host.pendingDelays.isEmpty)
}

@Test func grantingAccessibilityMidSessionWatchesRunningBrowsers() {
    let host = FakeBrowserWatchHost(trusted: false, running: [7, 9])
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }
    #expect(events.watchedProcessIDs.isEmpty)
    #expect(host.pendingDelays == [BrowserWindowEvents.trustCheck])

    host.fireNextTimer()
    #expect(events.watchedProcessIDs.isEmpty)
    host.isTrusted = true
    host.fireNextTimer()
    host.createWindow(in: 9)

    #expect(events.watchedProcessIDs == [7, 9])
    #expect(count.value == 1)
    events.stop()
}

@Test func aBrowserThatQuitsIsForgottenAndARelaunchIsWatchedAgain() {
    let host = FakeBrowserWatchHost(running: [7])
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }
    #expect(events.watchedProcessIDs == [7])

    host.terminate(7)
    #expect(events.watchedProcessIDs.isEmpty)
    host.launch(7)
    host.createWindow(in: 7)

    #expect(events.watchedProcessIDs == [7])
    #expect(host.attemptCount(7) == 2)
    #expect(count.value == 2)
    events.stop()
}

@Test func aBrowserThatQuitsWhileRetryingStopsRetrying() {
    let host = FakeBrowserWatchHost(running: [7])
    host.failWatches(of: 7, times: 100)
    let events = BrowserWindowEvents(host: host)
    events.start {}

    host.terminate(7)

    #expect(host.pendingDelays.isEmpty)
    events.stop()
}

@Test func aBrowserThatQuitDuringTheInitialScanIsNotWatched() {
    let host = FakeBrowserWatchHost(running: [7, 8])
    host.duringNextWatch { host.terminate(8) }
    let events = BrowserWindowEvents(host: host)
    events.start {}
    #expect(host.attemptCount(8) == 0)
    #expect(events.watchedProcessIDs == [7])
    events.stop()
}

@Test func anEarlyRetryKeepsItsSuccessfulObserver() {
    let host = FakeBrowserWatchHost(running: [7], immediateFirstTimer: true)
    host.failWatches(of: 7, times: 1)
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }
    host.createWindow(in: 7)
    #expect(count.value == 1)
    #expect(host.attemptCount(7) == 2)
    #expect(host.pendingDelays.isEmpty)
    #expect(events.watchedProcessIDs == [7])
    events.stop()
}

@Test func quittingDuringAFailedWatchDoesNotScheduleARetry() {
    let host = FakeBrowserWatchHost(running: [7])
    host.failWatches(of: 7, times: 1)
    host.duringNextWatch { host.terminate(7) }
    let events = BrowserWindowEvents(host: host)
    events.start {}

    #expect(host.pendingDelays.isEmpty)
    host.fireNextTimer()
    #expect(host.attemptCount(7) == 1)
    events.stop()
}

@Test func quittingDuringASuccessfulWatchCancelsTheLateObserver() {
    let host = FakeBrowserWatchHost(running: [7])
    host.duringNextWatch { host.terminate(7) }
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }

    host.createWindow(in: 7)
    #expect(events.watchedProcessIDs.isEmpty)
    #expect(count.value == 0)
    events.stop()
}

@Test func aLateWatchCannotReplaceARelaunchWithTheSameProcessID() {
    let host = FakeBrowserWatchHost(running: [7])
    host.duringNextWatch {
        host.terminate(7)
        host.launch(7)
    }
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }

    #expect(host.attemptCount(7) == 2)
    #expect(events.watchedProcessIDs == [7])
    #expect(count.value == 1)
    host.createWindow(in: 7)
    #expect(count.value == 2)
    events.stop()
    host.createWindow(in: 7)
    #expect(count.value == 2)
}

@Test func aLaunchBeforeAccessibilityIsGrantedFiresAndIsWatchedOnceGranted() {
    let host = FakeBrowserWatchHost(trusted: false)
    let events = BrowserWindowEvents(host: host)
    let count = EventCount()
    events.start { count.add() }

    host.launch(5)
    #expect(count.value == 1)
    #expect(host.attemptCount(5) == 0)

    host.isTrusted = true
    host.fireNextTimer()

    #expect(events.watchedProcessIDs == [5])
    #expect(host.attemptCount(5) == 1)
    events.stop()
}
