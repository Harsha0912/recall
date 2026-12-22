import AppKit
import ApplicationServices
import RecallCore

public protocol BrowserWatchToken: Sendable {
    func cancel()
}

public protocol BrowserWatchHost: Sendable {
    var isTrusted: Bool { get }

    func runningBrowsers() -> [Int32]

    func observeBrowsers(
        launched: @escaping @Sendable (Int32) -> Void,
        quit: @escaping @Sendable (Int32) -> Void
    ) -> any BrowserWatchToken

    func watchWindowsCreated(processID: Int32, onEvent: @escaping @Sendable () -> Void)
        -> (any BrowserWatchToken)?

    func schedule(after delay: Duration, _ work: @escaping @Sendable () -> Void)
        -> any BrowserWatchToken
}

public struct LiveBrowserWatchHost: BrowserWatchHost {
    let detection: BrowserDetection
    private let list: LiveExclusions

    public init(
        detection: BrowserDetection = .shared,
        exclusions: ExclusionList = .defaults,
        live: LiveExclusions? = nil
    ) {
        self.detection = detection
        list = live ?? LiveExclusions(exclusions)
    }

    public var isTrusted: Bool { AccessibilityReader.isTrusted }

    public func runningBrowsers() -> [Int32] {
        NSWorkspace.shared.runningApplications.compactMap(browserProcessID)
    }

    public func observeBrowsers(
        launched: @escaping @Sendable (Int32) -> Void,
        quit: @escaping @Sendable (Int32) -> Void
    ) -> any BrowserWatchToken {
        let center = NSWorkspace.shared.notificationCenter
        let host = self
        let launch = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { note in
            if let processID = host.browserProcessID(in: note) { launched(processID) }
        }
        let termination = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: nil
        ) { note in
            if let processID = host.browserProcessID(in: note) { quit(processID) }
        }
        return NotificationToken(observers: [launch, termination])
    }

    public func watchWindowsCreated(processID: Int32, onEvent: @escaping @Sendable () -> Void)
        -> (any BrowserWatchToken)?
    {
        var created: AXObserver?
        guard AXObserverCreate(processID, relayBrowserWindowEvent, &created) == .success,
            let observer = created
        else { return nil }
        let relay = Unmanaged.passRetained(EventRelay(onEvent: onEvent))
        let added = AXObserverAddNotification(
            observer,
            AXUIElementCreateApplication(processID),
            kAXWindowCreatedNotification as CFString,
            relay.toOpaque()
        )
        guard added == .success else {
            relay.release()
            return nil
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return ObserverToken(observer: observer, relay: relay)
    }

    public func schedule(after delay: Duration, _ work: @escaping @Sendable () -> Void)
        -> any BrowserWatchToken
    {
        let item = DispatchWorkItem(block: work)
        let seconds =
            Double(delay.components.seconds)
            + Double(delay.components.attoseconds) / 1e18
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return WorkItemToken(item: item)
    }

    private func browserProcessID(in note: Notification) -> Int32? {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            .flatMap(browserProcessID)
    }

    private func browserProcessID(_ app: NSRunningApplication) -> Int32? {
        guard let bundleID = app.bundleIdentifier,
            watches(bundleID: bundleID, bundleURL: app.bundleURL)
        else { return nil }
        return app.processIdentifier
    }

    func watches(bundleID: String, bundleURL: URL?) -> Bool {
        detection.isBrowser(bundleID: bundleID, bundleURL: bundleURL)
            || detection.needsPrivateTitleCheck(bundleID: bundleID, exclusions: list.current)
    }
}

private struct NotificationToken: BrowserWatchToken, @unchecked Sendable {
    let observers: [NSObjectProtocol]

    func cancel() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}

private struct WorkItemToken: BrowserWatchToken, @unchecked Sendable {
    let item: DispatchWorkItem

    func cancel() {
        item.cancel()
    }
}

private struct ObserverToken: BrowserWatchToken, @unchecked Sendable {
    let observer: AXObserver
    let relay: Unmanaged<EventRelay>

    func cancel() {
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .commonModes
        )
        let relay = relay
        DispatchQueue.main.async {
            relay.release()
        }
    }
}

final class EventRelay: Sendable {
    let onEvent: @Sendable () -> Void

    init(onEvent: @escaping @Sendable () -> Void) {
        self.onEvent = onEvent
    }
}

private func relayBrowserWindowEvent(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    Unmanaged<EventRelay>.fromOpaque(refcon).takeUnretainedValue().onEvent()
}
