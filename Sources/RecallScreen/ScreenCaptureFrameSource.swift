import AppKit
import CoreGraphics
import OSLog
import RecallCore
import ScreenCaptureKit

public actor ScreenCaptureFrameSource: FrameSource {
    public static let refreshInterval: Duration = .seconds(2)

    private var streams: [DisplayStream] = []
    private var exclusions = ExclusionList.defaults
    private var lastPlan: CaptureFilterPlan?
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let gate = CaptureGate(exclusions: .defaults)
    private let addresses = BrowserWindowAddresses()
    private var refresher: CoalescingRefresh?
    private var held = HeldFrames(maxFramesPerSecond: 1)
    private var deliver: (@Sendable (ScreenFrame) -> Void)?
    private let windowEvents: any WindowEventWatch = BrowserWindowEvents()

    public init() {}

    public func leftOutNote() -> String? {
        lastPlan?.leftOutNote
    }

    public func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw FrameSourceError.permissionMissing
        }
        exclusions = settings.exclusions
        deliver = onFrame
        let (content, plan) = try await survey()
        guard !content.displays.isEmpty else { throw FrameSourceError.noDisplays }
        held = HeldFrames(
            maxFramesPerSecond: settings.maxFramesPerSecond,
            displays: content.displays.count
        )
        lastPlan = plan
        gate.filterApplied(plan, exclusions: exclusions)
        Self.log(plan)
        do {
            for display in content.displays {
                let stream = try DisplayStream(
                    display: display,
                    filter: content.filter(for: display, plan: plan),
                    settings: settings,
                    onFrame: gated(displayFrame: display.frame),
                    onStop: onStop
                )
                try await stream.start()
                streams.append(stream)
            }
        } catch {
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
        windowEvents.stop()
        held.reset()
        deliver = nil
        lastPlan = nil
        gate.reset()
    }

    func refresh() async {
        await refresher?.request()
    }

    private func gated(displayFrame: CGRect) -> @Sendable (ScreenFrame) -> Void {
        let gate = self.gate
        let held = self.held
        return { [weak self] frame in
            if gate.allowsFrame(onDisplayAt: displayFrame) {
                held.add(frame)
            } else {
                Task { await self?.refresh() }
            }
        }
    }

    private func survey() async throws -> (SCShareableContent, CaptureFilterPlan) {
        try await CaptureSurvey(exclusions: exclusions, addresses: addresses).take()
    }

    private func refreshOnce() async {
        guard !streams.isEmpty else { return }
        let startedAt = Date()
        guard let (content, plan) = try? await survey(), !streams.isEmpty else { return }
        var appliedAt: Date?
        var tightened = false
        if plan != lastPlan {
            tightened = lastPlan.map { plan.tightens(from: $0) } ?? true
            gate.filterChanging()
            var applied = true
            for stream in streams {
                guard
                    let display = content.displays.first(where: {
                        $0.displayID == stream.displayID
                    })
                else {
                    applied = false
                    continue
                }
                nonisolated(unsafe) let filter = content.filter(for: display, plan: plan)
                applied = await stream.update(filter) && applied
            }
            guard applied else {
                held.dropAll()
                return
            }
            appliedAt = Date()
            lastPlan = plan
            gate.filterApplied(plan, exclusions: exclusions)
            Self.log(plan)
        }
        let released = held.surveyFinished(
            startedAt: startedAt,
            appliedAt: appliedAt,
            tightened: tightened
        )
        for frame in released {
            deliver?(frame)
        }
    }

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
        let held = self.held
        windowEvents.start { [weak self] in
            held.windowAppeared(at: Date())
            Task { await self?.refresh() }
        }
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
