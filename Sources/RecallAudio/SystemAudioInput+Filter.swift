import AppKit
import ScreenCaptureKit

// Keeping the system audio filter up to date: which apps to leave out, and
// a new filter when that changes.

extension SystemAudioInput {
    /// Every two seconds, works out again which apps to leave out, and
    /// gives the stream a new filter when that changed.
    func startRefreshing() {
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.refreshFilter()
            }
        }
        // An app that just launched may be one to leave out: check at once.
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.refreshFilter() }
        }
        lock.withLock {
            refreshTask = task
            launchObserver = observer
        }
    }

    func refreshFilter() async {
        guard
            let content = try? await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            ), let display = content.displays.first
        else { return }
        let excluded = await processIDsToExclude(content)
        let stream = lock.withLock { () -> SCStream? in
            guard self.stream != nil, excluded != excludedProcessIDs else { return nil }
            excludedProcessIDs = excluded
            return self.stream
        }
        guard let stream else { return }
        let filter = Self.filter(display: display, content: content, excluding: excluded)
        do {
            try await stream.updateContentFilter(filter)
            Self.log(excluded)
        } catch {
            AudioLog.logger.error(
                "system audio filter not updated: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// One log line per filter, with counts only, never app names.
    static func log(_ excluded: Set<Int32>?) {
        if let excluded {
            AudioLog.logger.log("system audio filter: leaving out \(excluded.count) apps")
        } else {
            AudioLog.logger.log("system audio filter: leaving out every app")
        }
    }

    /// The listed apps to leave out, or nil to leave out every app: a
    /// browser has a window we must not record, or an excluded app plays
    /// with no window. Sets the status note to say which.
    func processIDsToExclude(_ content: SCShareableContent) async -> Set<Int32>? {
        let silence = await silencedApps()
        let unlisted = SystemAudioExclusions.unlistedSilencedApps(
            running: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier),
            listed: content.applications.map(\.bundleIdentifier),
            silenced: silence.bundleIDs
        )
        let note =
            silence.everything
            ? "silenced: \(silence.reason ?? "privacy")"
            : unlisted.isEmpty ? nil : "silenced: an excluded app plays with no window"
        lock.withLock { self.note = note }
        guard note == nil else { return nil }
        return SystemAudioExclusions.processIDs(
            running: content.applications.map { ($0.processID, $0.bundleIdentifier) },
            silenced: silence.bundleIDs
        )
    }

    /// The whole display, minus the excluded apps: their windows and their
    /// sound. With nil, no app at all, so nothing is heard.
    static func filter(
        display: SCDisplay,
        content: SCShareableContent,
        excluding excluded: Set<Int32>?
    ) -> SCContentFilter {
        guard let excluded else {
            return SCContentFilter(display: display, including: [], exceptingWindows: [])
        }
        return SCContentFilter(
            display: display,
            excludingApplications: content.applications.filter {
                excluded.contains($0.processID)
            },
            exceptingWindows: []
        )
    }
}
