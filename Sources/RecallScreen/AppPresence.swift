import AppKit
import RecallCore

struct RunningApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
    var insideBundleIDs: Set<String>? = []

    var allBundleIDs: Set<String> {
        (insideBundleIDs ?? []).union([bundleID]).filter { !$0.isEmpty }
    }
}

final class AppPresence: @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant
    typealias Reader = @Sendable (@escaping @Sendable (Reading?) -> Void) -> Void

    static let settle: Duration = .seconds(5)
    static let longestGap: Duration = .seconds(6)
    static let memory: Duration = .seconds(60)
    static let promptAnswer: Duration = .milliseconds(200)
    static let systemPanels: Set<String> = [
        "com.apple.notificationcenterui", "com.apple.usernotificationcenter",
        "com.apple.chrono.widgetrenderer-activities",
    ]

    struct Reading: Equatable, Sendable {
        var apps: [RunningApp]
        var ownWindowShown = false
        var approvedWindowShown = false
    }

    struct Survey {
        var apps: [ScreenApp]
        var windows: [ScreenWindow]
        var exceptedWindowIDs: Set<UInt32>
        var browserReads: BrowserWindowReads
        var titleReads: WindowTitleReads
    }

    enum Known: Equatable, Sendable {
        case apps(Set<String>)
        case refused(ShareRefusal)
    }

    private struct Sighting {
        var askedAt: Instant
        var answeredAt: Instant
        var known: Known
        var isComplete: Bool
        var approvedWindowShown = false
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
        let asked = now()
        read { [weak self] reading in self?.saw(reading, askedAt: asked) }
    }

    func lostTrack() {
        record(.refused(.lostTrack), askedAt: nil, in: \.running)
        record(.refused(.lostTrack), askedAt: nil, in: \.surveys)
    }

    func appChanged(_ app: RunningApp?) {
        let known: Known =
            app.map { app in
                refusal(of: app).map(Known.refused) ?? .apps(names([app]))
            } ?? .refused(.unreadable)
        record(known, askedAt: nil, in: \.running)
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
        let panelShown = survey.windows.contains { window in
            window.isOnScreen && Self.isSystemPanel(apps[window.processID]?.bundleID)
        }
        let known: Known =
            if !leftOut.isEmpty {
                .refused(.excludedApp)
            } else if !unsafe.isEmpty {
                .refused(.privateWindow)
            } else if panelShown {
                .refused(.systemPanel)
            } else {
                .apps([])
            }
        record(known, askedAt: time, in: \.surveys)
    }

    private static func isSystemPanel(_ bundleID: String?) -> Bool {
        bundleID.map { systemPanels.contains($0.lowercased()) } ?? false
    }

    func surveyFailed(at time: Instant) {
        record(.refused(.unreadable), askedAt: time, in: \.surveys)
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
        guard case .apps(let all) = known(from: start, through: end) else { return nil }
        return all
    }

    func known(
        from start: Instant,
        through end: Instant,
        showingRecall: Bool = false
    ) -> Known {
        lock.withLock {
            guard let seen = Self.covering(running, from: start, through: end),
                let surveyed = Self.covering(surveys, from: start, through: end)
            else { return .refused(.noProof) }
            var all: Set<String> = []
            for sighting in seen + surveyed {
                if sighting.approvedWindowShown, !showingRecall { return .refused(.recallWindow) }
                switch sighting.known {
                case .apps(let bundleIDs): all.formUnion(bundleIDs)
                case .refused: return sighting.known
                }
            }
            return .apps(all)
        }
    }

    func judged(_ frame: ScreenFrame) -> (frame: ScreenFrame, refusal: ShareRefusal?) {
        var sealed = frame
        sealed.shareApps = nil
        guard let shown = frame.shareApps else { return (sealed, .unknownApp) }
        guard let visible = frame.apps, !visible.bundleIDs.contains(where: Self.isSystemPanel)
        else { return (sealed, .systemPanel) }
        let drawn = frame.drawnAt ?? frame.earliestCapture
        let proof = known(
            from: min(drawn, frame.earliestCapture),
            through: frame.heldAt,
            showingRecall: frame.ownWindow != nil
        )
        switch proof {
        case .refused(let refusal):
            return (sealed, refusal)
        case .apps(let running):
            let apps = VisibleApps(
                bundleIDs: running.union(shown.bundleIDs).sorted(),
                browserWindows: shown.browserWindows
            )
            guard apps.isWellFormed else { return (sealed, .badList) }
            sealed.shareApps = apps
            return (sealed, nil)
        }
    }

    private static func covering(
        _ sightings: [Sighting],
        from start: Instant,
        through end: Instant
    ) -> ArraySlice<Sighting>? {
        let settled = sightings.lastIndex { $0.isComplete && $0.answeredAt <= start - settle }
        guard let settled else { return nil }
        let complete = sightings[settled...].filter(\.isComplete)
        guard complete.contains(where: { $0.askedAt >= end }),
            zip(complete, complete.dropFirst()).allSatisfy({
                $1.answeredAt - $0.askedAt <= longestGap
            })
        else { return nil }
        return sightings[settled...]
    }

    private func saw(_ reading: Reading?, askedAt asked: Instant) {
        record(
            judge(reading, askedAt: asked),
            askedAt: asked,
            approvedWindowShown: reading?.approvedWindowShown ?? false,
            in: \.running
        )
    }

    private func judge(_ reading: Reading?, askedAt asked: Instant) -> Known {
        guard now() - asked <= Self.promptAnswer else { return .refused(.lateAnswer) }
        guard let reading, !reading.apps.isEmpty else { return .refused(.unreadable) }
        if let refusal = reading.apps.lazy.compactMap({ [self] in refusal(of: $0) }).first {
            return .refused(refusal)
        }
        guard !reading.ownWindowShown else { return .refused(.recallWindow) }
        return .apps(names(reading.apps))
    }

    private func names(_ apps: [RunningApp]) -> Set<String> {
        Set(
            apps.lazy.filter { [self] in $0.processID != ownProcessID }
                .flatMap(\.allBundleIDs)
                .filter { [self] in !isRecall($0) }
        )
    }

    private func isRecall(_ bundleID: String) -> Bool {
        !ownBundleID.isEmpty && bundleID.lowercased() == ownBundleID
    }

    private func refusal(of app: RunningApp) -> ShareRefusal? {
        let isExcluded = app.allBundleIDs.contains {
            CaptureFilterPlan.belongs(bundleID: $0, toAnyOf: excluded)
        }
        if isExcluded { return .excludedApp }
        return app.insideBundleIDs == nil ? .unreadable : nil
    }

    private func record(
        _ known: Known,
        askedAt asked: Instant?,
        approvedWindowShown: Bool = false,
        in history: ReferenceWritableKeyPath<AppPresence, [Sighting]>
    ) {
        lock.withLock {
            let time = now()
            self[keyPath: history].append(
                Sighting(
                    askedAt: min(asked ?? time, time),
                    answeredAt: time,
                    known: known,
                    isComplete: asked != nil,
                    approvedWindowShown: approvedWindowShown
                )
            )
            let cutoff = time - Self.memory
            if let anchor = self[keyPath: history].lastIndex(where: {
                $0.isComplete && $0.answeredAt <= cutoff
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
            DispatchQueue.main.async {
                MainActor.assumeIsolated { done(current()) }
            }
        }
    }

    struct OwnWindow {
        var isMinimized = false
        var isNormal = false
        var isApproved = false
    }

    static func reading(_ apps: [RunningApp], own windows: [OwnWindow]) -> Reading {
        let isApproved = { (window: OwnWindow) in window.isApproved && !window.isMinimized }
        let shown = windows.filter { $0.isMinimized || $0.isNormal }
        return Reading(
            apps: apps,
            ownWindowShown: !shown.allSatisfy(isApproved),
            approvedWindowShown: shown.contains(where: isApproved)
        )
    }

    @MainActor private static func current() -> Reading {
        let windows = (NSApp?.windows ?? []).map { window in
            OwnWindow(
                isMinimized: window.isMiniaturized,
                isNormal: window.isVisible
                    && (0...ScreenWindow.floatingLayer).contains(window.level.rawValue)
                    && window.frame.width >= ScreenWindow.normalMinimumSide
                    && window.frame.height >= ScreenWindow.normalMinimumSide,
                isApproved: UInt32(exactly: window.windowNumber).map(OwnWindows.shared.isApproved)
                    ?? false
            )
        }
        return reading(NSWorkspace.shared.runningApplications.map(RunningApp.init), own: windows)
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
            bundleID: app.bundleIdentifier ?? "",
            insideBundleIDs: EnclosingBundles.shared.bundleIDs(
                of: app.executableURL ?? app.bundleURL,
                process: app.processIdentifier
            )
        )
    }
}

final class EnclosingBundles: @unchecked Sendable {
    static let shared = EnclosingBundles()
    static let mostKnown = 4_096

    private struct Program: Hashable {
        var processID: Int32
        var path: String
    }

    private let lock = NSLock()
    private var known: [Program: Set<String>] = [:]
    private let identify: @Sendable (URL) -> String?

    init(identify: @escaping @Sendable (URL) -> String? = EnclosingBundles.identifier) {
        self.identify = identify
    }

    func bundleIDs(of file: URL?, process processID: Int32) -> Set<String>? {
        guard let file else { return nil }
        let program = Program(processID: processID, path: file.path)
        if let found = lock.withLock({ known[program] }) { return found }
        var folder = file.resolvingSymlinksInPath().standardizedFileURL
        var found: Set<String> = []
        while folder.pathComponents.count > 1 {
            if folder.pathExtension.lowercased() == "app" {
                guard let name = identify(folder) else { return nil }
                if !name.isEmpty { found.insert(name) }
            }
            folder.deleteLastPathComponent()
        }
        lock.withLock {
            if known.count >= Self.mostKnown { known = [:] }
            known[program] = found
        }
        return found
    }

    static func identifier(of app: URL) -> String? {
        for place in ["Contents/Info.plist", "Info.plist"] {
            guard let info = NSDictionary(contentsOf: app.appending(path: place)) else { continue }
            return info["CFBundleIdentifier"] as? String ?? ""
        }
        return Bundle(url: app)?.bundleIdentifier
    }
}
