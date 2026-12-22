import AppKit
import RecallCore

struct RunningApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
}

final class AppPresence: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant
    typealias Reader = @Sendable (@escaping @Sendable (Reading?) -> Void) -> Void

    static let settle: Duration = .seconds(5)
    static let longestGap: Duration = .seconds(6)
    static let memory: Duration = .seconds(60)

    struct Reading: Equatable, Sendable {
        var apps: [RunningApp]
        var ownWindowShown = false
    }

    struct Survey {
        var apps: [ScreenApp]
        var windows: [ScreenWindow]
        var exceptedWindowIDs: Set<UInt32>
        var browserReads: BrowserWindowReads
        var titleReads: WindowTitleReads
    }

    private struct Sighting {
        var at: Instant
        var bundleIDs: Set<String>?
        var isComplete = true
    }

    private let lock = NSLock()
    private var running: [Sighting] = []
    private var surveys: [Sighting] = []
    private var barred: Set<UInt32> = []
    private let protected: ExclusionList
    private let excluded: [String]
    private let ownProcessID: Int32
    private let ownBundleID: String
    private let read: Reader
    private let now: @Sendable () -> Instant

    init(
        exclusions: ExclusionList,
        ownProcessID: Int32,
        ownBundleID: String,
        read: @escaping Reader = AppPresence.live,
        now: @escaping @Sendable () -> Instant = { .now }
    ) {
        var protected = exclusions
        protected.recordsPrivateWindows = false
        self.protected = protected
        excluded = exclusions.effectiveBundleIDs.map { $0.lowercased() }
        self.ownProcessID = ownProcessID
        self.ownBundleID = ownBundleID.lowercased()
        self.read = read
        self.now = now
    }

    func look() {
        read { [weak self] reading in self?.saw(reading) }
    }

    func appChanged(_ app: RunningApp?) {
        let names = app.flatMap { isExcluded($0) ? nil : names([$0]) }
        record(names, isComplete: false, in: \.running)
        look()
    }

    func surveyed(_ survey: Survey, at time: Instant) {
        let leftOut = CaptureFilterPlan.leftOut(
            apps: survey.apps,
            exclusions: protected,
            ownProcessID: ScreenWindow.noOwner,
            ownBundleID: nil
        )
        let apps = Dictionary(survey.apps.map { ($0.processID, $0) }) { first, _ in first }
        let before = lock.withLock { barred }
        let unsafe = Set(
            survey.windows.lazy.filter { [self] window in
                guard let app = apps[window.processID], app.processID != ownProcessID else {
                    return false
                }
                return isUnsafe(window, of: app, in: survey)
                    || (before.contains(window.windowID) && !window.isNormalOnScreen)
            }.map(\.windowID)
        )
        lock.withLock { barred = unsafe }
        record(leftOut.isEmpty && unsafe.isEmpty ? [] : nil, at: time, in: \.surveys)
    }

    func surveyFailed(at time: Instant) {
        record(nil, at: time, in: \.surveys)
    }

    private func isUnsafe(_ window: ScreenWindow, of app: ScreenApp, in survey: Survey) -> Bool {
        if protected.isPrivateWindow(title: window.title)
            || survey.titleReads.isPrivate(window, exclusions: protected)
            || survey.browserReads.titlePrivacy(of: window.windowID, exclusions: protected)
                == .privateWindow
        {
            return true
        }
        guard window.mayShowAPage else { return false }
        if isRecall(app.bundleID)
            || ScreenPrivacy.isAlwaysPrivate(bundleID: app.bundleID, exclusions: protected)
        {
            return true
        }
        guard app.isBrowser else {
            return survey.exceptedWindowIDs.contains(window.windowID)
        }
        var shown = window
        shown.isOnScreen = true
        let read = BrowserVideoRead(
            window: shown,
            app: app,
            reads: survey.browserReads,
            exclusions: protected
        )
        guard read != .cleared else { return false }
        return survey.browserReads.page(of: window.windowID) != nil || !window.isTiny
    }

    func bundleIDs(from start: Instant, through end: Instant) -> Set<String>? {
        lock.withLock {
            guard let seen = Self.covering(running, from: start, through: end),
                let surveyed = Self.covering(surveys, from: start, through: end)
            else { return nil }
            var all: Set<String> = []
            for sighting in seen + surveyed {
                guard let bundleIDs = sighting.bundleIDs else { return nil }
                all.formUnion(bundleIDs)
            }
            return all
        }
    }

    func sealed(_ frame: ScreenFrame) -> ScreenFrame {
        guard let known = frame.shareApps else { return frame }
        var sealed = frame
        sealed.shareApps = bundleIDs(from: frame.earliestCapture, through: frame.heldAt).map {
            VisibleApps(
                bundleIDs: $0.union(known.bundleIDs).sorted(),
                browserWindows: known.browserWindows
            )
        }
        if sealed.shareApps?.isWellFormed == false { sealed.shareApps = nil }
        return sealed
    }

    private static func covering(
        _ sightings: [Sighting],
        from start: Instant,
        through end: Instant
    ) -> ArraySlice<Sighting>? {
        let settled = sightings.lastIndex { $0.isComplete && $0.at <= start - settle }
        guard let settled else { return nil }
        let complete = sightings[settled...].filter(\.isComplete)
        guard let last = complete.last, last.at >= end,
            zip(complete, complete.dropFirst()).allSatisfy({ $1.at - $0.at <= longestGap })
        else { return nil }
        return sightings[settled...]
    }

    private func saw(_ reading: Reading?) {
        guard let reading, !reading.apps.isEmpty, !reading.ownWindowShown,
            !reading.apps.contains(where: isExcluded)
        else { return record(nil, in: \.running) }
        record(names(reading.apps), in: \.running)
    }

    private func names(_ apps: [RunningApp]) -> Set<String> {
        Set(
            apps.lazy.filter { [self] in
                $0.processID != ownProcessID && !$0.bundleID.isEmpty && !isRecall($0.bundleID)
            }.map(\.bundleID)
        )
    }

    private func isRecall(_ bundleID: String) -> Bool {
        !ownBundleID.isEmpty && bundleID.lowercased() == ownBundleID
    }

    private func isExcluded(_ app: RunningApp) -> Bool {
        CaptureFilterPlan.belongs(bundleID: app.bundleID, toAnyOf: excluded)
    }

    private func record(
        _ bundleIDs: Set<String>?,
        at asked: Instant? = nil,
        isComplete: Bool = true,
        in history: ReferenceWritableKeyPath<AppPresence, [Sighting]>
    ) {
        lock.withLock {
            let asked = asked ?? now()
            let time = max(asked, self[keyPath: history].last?.at ?? asked)
            self[keyPath: history].append(
                Sighting(at: time, bundleIDs: bundleIDs, isComplete: isComplete)
            )
            let cutoff = time - Self.memory
            if let anchor = self[keyPath: history].lastIndex(where: {
                $0.isComplete && $0.at <= cutoff
            }) {
                self[keyPath: history].removeFirst(anchor)
            }
        }
    }
}

extension ScreenWindow {
    fileprivate var isTiny: Bool {
        !frame.isEmpty && (frame.width < Self.tinySide || frame.height < Self.tinySide)
    }
}

extension AppPresence {
    static let live: Reader = { done in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let apps = NSWorkspace.shared.runningApplications.map(RunningApp.init)
                let shown = NSApp?.windows.contains { window in
                    window.isMiniaturized
                        || (window.isVisible
                            && (0...ScreenWindow.floatingLayer).contains(window.level.rawValue)
                            && window.frame.width >= ScreenWindow.normalMinimumSide
                            && window.frame.height >= ScreenWindow.normalMinimumSide)
                }
                done(Reading(apps: apps, ownWindowShown: shown ?? false))
            }
        }
    }
}

extension AppPresence {
    func watchRunningApps() -> NSKeyValueObservation {
        NSWorkspace.shared.observe(\.runningApplications, options: [.new, .old]) {
            [weak self] _, change in
            for app in (change.newValue ?? []) + (change.oldValue ?? []) {
                self?.appChanged(RunningApp(app))
            }
        }
    }
}

extension RunningApp {
    init(_ app: NSRunningApplication) {
        self.init(
            processID: app.processIdentifier,
            bundleID: app.bundleIdentifier ?? ""
        )
    }
}
