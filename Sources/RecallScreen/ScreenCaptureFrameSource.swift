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
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw FrameSourceError.permissionMissing
        }
        exclusions = settings.exclusions
        let content = try await SCShareableContent.everything()
        guard !content.displays.isEmpty else { throw FrameSourceError.noDisplays }
        let plan = content.capturePlan(exclusions: exclusions)
        lastPlan = plan
        do {
            for display in content.displays {
                let stream = try DisplayStream(
                    display: display,
                    filter: content.filter(for: display, plan: plan),
                    settings: settings,
                    onFrame: onFrame,
                    onStop: onStop
                )
                try await stream.start()
                streams.append(stream)
            }
        } catch {
            // Never leave one display recording when the start failed.
            await stop()
            throw error
        }
        watchForChanges(onStop: onStop)
    }

    public func stop() async {
        refreshTask?.cancel()
        refreshTask = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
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
        guard !streams.isEmpty, let content = try? await SCShareableContent.everything() else {
            return
        }
        let plan = content.capturePlan(exclusions: exclusions)
        guard plan != lastPlan else { return }
        lastPlan = plan
        for stream in streams {
            guard let display = content.displays.first(where: { $0.displayID == stream.displayID })
            else { continue }
            stream.update(content.filter(for: display, plan: plan))
        }
    }

    private func watchForChanges(onStop: @escaping @Sendable (String) -> Void) {
        // A display plugged in, unplugged or resized: the streams were made
        // for the old set, so the recorder starts them again.
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: nil
            ) { _ in onStop("the displays changed") }
        )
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
}
