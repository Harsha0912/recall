import AppKit
import RecallCore

struct RunningApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
    var showsInterface = true
}

final class AppPresence: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant

    static let settle: Duration = .seconds(5)
    static let longestGap: Duration = .seconds(6)
    static let memory: Duration = .seconds(60)

    struct Reading: Equatable, Sendable {
        var apps: [RunningApp]
        var ownWindowShown = false
    }

    private struct Sighting {
        var at: Instant
        var bundleIDs: Set<String>?
    }

    private let lock = NSLock()
    private var running: [Sighting] = []
    private var surveys: [Sighting] = []
    private let protected: ExclusionList
    private let excluded: [String]
    private let ownProcessID: Int32
    private let ownBundleID: String
    private let read: @Sendable (@escaping @Sendable (Reading?) -> Void) -> Void
    private let now: @Sendable () -> Instant

    init(
        exclusions: ExclusionList,
        ownProcessID: Int32,
        ownBundleID: String,
        read: @escaping @Sendable (@escaping @Sendable (Reading?) -> Void) -> Void = AppPresence
            .live,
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
        guard let app else { return record(nil, in: \.running) }
        record(isExcluded(app) ? nil : names([app]), in: \.running)
        look()
    }

    func surveyed(
        apps: [ScreenApp],
        windows: [ScreenWindow],
        plan: CaptureFilterPlan,
        at time: Instant
    ) {
        let leftOut = CaptureFilterPlan.leftOut(
            apps: apps,
            exclusions: protected,
            ownProcessID: ScreenWindow.noOwner,
            ownBundleID: nil
        )
        let others = Set(
            apps.lazy.filter { [self] in
                $0.processID != ownProcessID && isRecall($0.bundleID)
            }.map(\.processID)
        )
        let unsafe = windows.contains { window in
            guard window.processID != ownProcessID else { return false }
            if protected.isPrivateWindow(title: window.title) { return true }
            guard window.mayShowAPage else { return false }
            return others.contains(window.processID)
                || plan.exceptedWindowIDs.contains(window.windowID)
                || plan.localOnlyBrowserWindows[window.windowID] != nil
        }
        record(leftOut.isEmpty && !unsafe ? [] : nil, at: time, in: \.surveys)
    }

    func bundleIDs(from start: Instant, through end: Instant) -> Set<String>? {
        lock.withLock {
            guard let seen = Self.covering(running, from: start, through: end),
                let surveyed = Self.covering(surveys, from: start, through: end),
                zip(seen, seen.dropFirst()).allSatisfy({ $1.at - $0.at <= Self.longestGap })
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
        guard let first = sightings.lastIndex(where: { $0.at <= start - settle }),
            let last = sightings.last, last.at >= end
        else { return nil }
        return sightings[first...]
    }

    private func saw(_ reading: Reading?) {
        guard let reading, !reading.apps.isEmpty, !reading.ownWindowShown,
            !reading.apps.contains(where: isExcluded)
        else { return record(nil, in: \.running) }
        record(names(reading.apps.filter(\.showsInterface)), in: \.running)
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
        in history: ReferenceWritableKeyPath<AppPresence, [Sighting]>
    ) {
        lock.withLock {
            let asked = asked ?? now()
            let time = max(asked, self[keyPath: history].last?.at ?? asked)
            self[keyPath: history].append(Sighting(at: time, bundleIDs: bundleIDs))
            let cutoff = time - Self.memory
            if let anchor = self[keyPath: history].lastIndex(where: { $0.at <= cutoff }) {
                self[keyPath: history].removeFirst(anchor)
            }
        }
    }
}

extension AppPresence {
    static let live: @Sendable (@escaping @Sendable (Reading?) -> Void) -> Void = { done in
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

extension RunningApp {
    init(_ app: NSRunningApplication) {
        self.init(
            processID: app.processIdentifier,
            bundleID: app.bundleIdentifier ?? "",
            showsInterface: app.activationPolicy != .prohibited
        )
    }
}
