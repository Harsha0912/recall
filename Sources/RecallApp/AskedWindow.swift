import AppKit

@MainActor
enum AskedWindow {
    static func show(
        _ window: NSWindow,
        comeForward: @MainActor () -> Void = { Self.comeForward() }
    ) {
        comeForward()
        window.makeKeyAndOrderFront(nil)
    }

    static func showQuietly(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    static func asking<Answer>(
        front: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        },
        switches: NotificationCenter = NSWorkspace.shared.notificationCenter,
        comeForward: @MainActor () -> Void = { Self.comeForward() },
        isActive: @MainActor () -> Bool = { NSApp.isActive },
        windows: @MainActor () -> Set<ObjectIdentifier> = { Self.openWindows },
        giveBack: @MainActor (NSRunningApplication) -> Void = { $0.activate(options: []) },
        _ question: () -> Answer
    ) -> Answer {
        let origin = Origin(front())
        let watcher = switches.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let key = NSWorkspace.applicationUserInfoKey
            guard let app = note.userInfo?[key] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { origin.moved(to: app) }
        }
        let before = windows()
        comeForward()
        defer {
            switches.removeObserver(watcher)
            if let app = origin.app, !app.isTerminated, isActive(), windows().isSubset(of: before) {
                giveBack(app)
            }
        }
        return question()
    }

    @MainActor struct Place {
        var app: NSRunningApplication?
        var windows: Set<ObjectIdentifier>

        static var current: Place {
            Place(app: NSWorkspace.shared.frontmostApplication, windows: openWindows)
        }

        func updated(to now: Place = .current) -> Place {
            guard let app = now.app, app != .current else { return self }
            return now
        }
    }

    static func answering<Answer>(
        askedFrom place: Place,
        takesKeyboard: Bool,
        front: @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        },
        comeForward: @MainActor () -> Void = { Self.comeForward() },
        isActive: @MainActor () -> Bool = { NSApp.isActive },
        windows: @MainActor () -> Set<ObjectIdentifier> = { Self.openWindows },
        giveBack: @MainActor (NSRunningApplication) -> Void = { $0.activate(options: []) },
        _ answer: () -> Answer
    ) -> Answer {
        let current = front()
        let isInRecall = current == .current
        let hasNewWindow = !windows().isSubset(of: place.windows)
        let origin = isInRecall && !hasNewWindow ? place.app : current
        let stayed = isInRecall || current == place.app
        return asking(
            front: { origin },
            comeForward: { if takesKeyboard, stayed { comeForward() } },
            isActive: isActive,
            windows: windows,
            giveBack: giveBack,
            answer
        )
    }

    @MainActor private final class Origin {
        private(set) var app: NSRunningApplication?

        init(_ front: NSRunningApplication?) {
            app = front == .current ? nil : front
        }

        func moved(to other: NSRunningApplication) {
            if app != nil, other != .current { app = other }
        }
    }

    private static var openWindows: Set<ObjectIdentifier> {
        Set(NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }.map(ObjectIdentifier.init))
    }

    private static func comeForward() {
        NSApp.activate(ignoringOtherApps: true)
    }
}
