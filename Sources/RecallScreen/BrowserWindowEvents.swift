import AppKit
import ApplicationServices
import RecallCore

public final class BrowserWindowEvents: WindowEventWatch, @unchecked Sendable {
    private let lock = NSLock()
    private var watched: [Int32: (observer: AXObserver, relay: Unmanaged<EventRelay>)] = [:]
    private var launchObserver: NSObjectProtocol?
    private var onEvent: (@Sendable () -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func start(onEvent: @escaping @Sendable () -> Void) {
        stop()
        lock.withLock { self.onEvent = onEvent }
        guard AccessibilityReader.isTrusted else { return }
        for app in NSWorkspace.shared.runningApplications {
            watch(app, firing: false)
        }
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
            else { return }
            self?.watch(app, firing: true)
        }
        lock.withLock { launchObserver = observer }
    }

    public func stop() {
        let (watched, launch) = lock.withLock {
            defer {
                self.watched = [:]
                launchObserver = nil
                onEvent = nil
            }
            return (self.watched, launchObserver)
        }
        if let launch {
            NSWorkspace.shared.notificationCenter.removeObserver(launch)
        }
        for entry in watched.values {
            Self.unwatch(entry.observer, relay: entry.relay)
        }
    }

    private func watch(_ app: NSRunningApplication, firing: Bool) {
        guard let bundleID = app.bundleIdentifier, BrowserURLReader.isBrowser(bundleID: bundleID),
            let onEvent = lock.withLock({ onEvent })
        else { return }
        let processID = app.processIdentifier
        var created: AXObserver?
        guard AXObserverCreate(processID, relayBrowserWindowEvent, &created) == .success,
            let observer = created
        else { return }
        let relay = Unmanaged.passRetained(EventRelay(onEvent: onEvent))
        let added = AXObserverAddNotification(
            observer,
            AXUIElementCreateApplication(processID),
            kAXWindowCreatedNotification as CFString,
            relay.toOpaque()
        )
        guard added == .success else {
            relay.release()
            return
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .commonModes
        )
        let replaced = lock.withLock {
            defer { watched[processID] = (observer, relay) }
            return watched[processID]
        }
        if let replaced {
            Self.unwatch(replaced.observer, relay: replaced.relay)
        }
        if firing {
            onEvent()
        }
    }

    private static func unwatch(_ observer: AXObserver, relay: Unmanaged<EventRelay>) {
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .commonModes
        )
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
