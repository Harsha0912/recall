import AppKit
import CoreGraphics
import OSLog
import RecallCore
import ScreenCaptureKit

/// The real frame source: one ScreenCaptureKit stream per display, with a
/// filter that leaves out excluded apps, private windows, browser windows
/// we cannot clear, and Recall itself.
///
/// The filter is rebuilt when an app launches or quits, every two seconds,
/// and whenever `CaptureGate` sees a window it does not know. Each stream
/// gets the new filter only when it differs, which is a cheap call that does
/// not restart it. While a new filter is applied, frames are dropped.
///
/// Needs the Screen Recording permission. Without it, `start` throws
/// `FrameSourceError.permissionMissing` and never shows a dialog.
public actor ScreenCaptureFrameSource: FrameSource {
    /// How often the window list and browser addresses are checked.
    public static let refreshInterval: Duration = .seconds(2)

    private var streams: [DisplayStream] = []
    private var exclusions = ExclusionList.defaults
    private var lastPlan: CaptureFilterPlan?
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let gate = CaptureGate(exclusions: .defaults)
    private let addresses = BrowserWindowAddresses()
    private var refresher: CoalescingRefresh?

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
        let (content, plan) = try await survey()
        guard !content.displays.isEmpty else { throw FrameSourceError.noDisplays }
        lastPlan = plan
        gate.filterApplied(plan, exclusions: exclusions)
        Self.log(plan)
        do {
            for display in content.displays {
                let stream = try DisplayStream(
                    display: display,
                    filter: content.filter(for: display, plan: plan),
                    settings: settings,
                    onFrame: gated(onFrame, displayFrame: display.frame),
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
        refresher = nil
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
        gate.reset()
    }

    /// Asks for a refresh: now, or right after the one in progress.
    func refresh() async {
        await refresher?.request()
    }

    /// Passes a frame on only when `CaptureGate` says the filter still
    /// matches the screen; otherwise drops it and asks for a refresh.
    private func gated(
        _ onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        displayFrame: CGRect
    ) -> @Sendable (ScreenFrame) -> Void {
        let gate = self.gate
        return { [weak self] frame in
            if gate.allowsFrame(onDisplayAt: displayFrame) {
                onFrame(frame)
            } else {
                Task { await self?.refresh() }
            }
        }
    }

    /// Reads the apps, windows and browser addresses, and plans the filter.
    private func survey() async throws -> (SCShareableContent, CaptureFilterPlan) {
        let content = try await SCShareableContent.everything()
        let windows = content.screenWindows()
        let browsers = Set(
            content.applications
                .filter { BrowserURLReader.isBrowser(bundleID: $0.bundleIdentifier) }
                .map(\.processID)
        )
        let urls = addresses.read(windows: windows, browserPIDs: browsers)
        return (content, content.capturePlan(exclusions: exclusions, browserURLs: urls))
    }

    /// One refresh: a new survey, and a new filter on every stream if the
    /// plan changed. Frames wait until every stream has the new filter.
    private func refreshOnce() async {
        guard !streams.isEmpty, let (content, plan) = try? await survey(), !streams.isEmpty
        else { return }
        guard plan != lastPlan else { return }
        gate.filterChanging()
        for stream in streams {
            guard let display = content.displays.first(where: { $0.displayID == stream.displayID })
            else { continue }
            // A filter is a value ScreenCaptureKit only reads; it is not
            // marked Sendable, so we tell the compiler handing it over is fine.
            nonisolated(unsafe) let filter = content.filter(for: display, plan: plan)
            await stream.update(filter)
        }
        lastPlan = plan
        gate.filterApplied(plan, exclusions: exclusions)
        Self.log(plan)
    }

    /// One log line per new filter, with counts only, never names.
    private static func log(_ plan: CaptureFilterPlan) {
        let leftOut = plan.exceptedWindowIDs.count
        Logger(subsystem: "io.github.harsha0912.recall", category: "visual").log(
            """
            visual filter: \(plan.includedProcessIDs.count) apps, \(leftOut) windows \
            left out, \(plan.clearedBrowserWindows.count) browser windows cleared
            """
        )
    }

    private func watchForChanges(onStop: @escaping @Sendable (String) -> Void) {
        refresher = CoalescingRefresh { [weak self] in await self?.refreshOnce() }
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
