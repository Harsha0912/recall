import AppKit
import CoreGraphics
import RecallCore
import ScreenCaptureKit

/// The real frame source: one ScreenCaptureKit stream per display, with a
/// filter that leaves out excluded apps, private windows and Recall itself.
///
/// The filter is rebuilt when an app launches or quits, and checked every
/// two seconds for new private windows. Each stream gets the new filter
/// only when it differs, which is a cheap call that does not restart it.
///
/// Needs the Screen Recording permission. Without it, `start` throws
/// `FrameSourceError.permissionMissing` and never shows a dialog.
public actor ScreenCaptureFrameSource: FrameSource {
    /// How often the window list is checked for new private windows.
    public static let refreshInterval: Duration = .seconds(2)

    private var streams: [DisplayStream] = []
    private var exclusions = ExclusionList.defaults
    private var lastPlan: CaptureFilterPlan?
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    public init() {}

    public func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void
    ) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw FrameSourceError.permissionMissing
        }
        exclusions = settings.exclusions
        let content = try await Self.shareableContent()
        guard !content.displays.isEmpty else { throw FrameSourceError.noDisplays }
        let plan = plan(for: content)
        lastPlan = plan
        for display in content.displays {
            let stream = try DisplayStream(
                display: display,
                filter: Self.filter(for: display, content: content, plan: plan),
                settings: settings,
                onFrame: onFrame
            )
            try await stream.start()
            streams.append(stream)
        }
        watchForChanges()
    }

    public func stop() async {
        refreshTask?.cancel()
        refreshTask = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
        for stream in streams {
            await stream.stop()
        }
        streams = []
        lastPlan = nil
    }

    /// Re-reads the running apps and windows and updates every stream's
    /// filter if the plan changed.
    func refresh() async {
        guard !streams.isEmpty, let content = try? await Self.shareableContent() else { return }
        let plan = plan(for: content)
        guard plan != lastPlan else { return }
        lastPlan = plan
        for stream in streams {
            guard let display = content.displays.first(where: { $0.displayID == stream.displayID })
            else { continue }
            stream.update(Self.filter(for: display, content: content, plan: plan))
        }
    }

    private func watchForChanges() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    Task { await self?.refresh() }
                }
            )
        }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                await self?.refresh()
            }
        }
    }

    private func plan(for content: SCShareableContent) -> CaptureFilterPlan {
        CaptureFilterPlan.make(
            apps: content.applications.map {
                ScreenApp(processID: $0.processID, bundleID: $0.bundleIdentifier)
            },
            windows: content.windows.compactMap { window in
                guard let owner = window.owningApplication else { return nil }
                return ScreenWindow(
                    windowID: window.windowID,
                    processID: owner.processID,
                    title: window.title ?? ""
                )
            },
            exclusions: exclusions,
            ownProcessID: ProcessInfo.processInfo.processIdentifier
        )
    }

    /// Every window, including ones on other Spaces, so a private window is
    /// already excepted when it is moved onto the screen.
    private static func shareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    private static func filter(
        for display: SCDisplay,
        content: SCShareableContent,
        plan: CaptureFilterPlan
    ) -> SCContentFilter {
        SCContentFilter(
            display: display,
            including: content.applications.filter {
                plan.includedProcessIDs.contains($0.processID)
            },
            exceptingWindows: content.windows.filter {
                plan.exceptedWindowIDs.contains($0.windowID)
            }
        )
    }
}
