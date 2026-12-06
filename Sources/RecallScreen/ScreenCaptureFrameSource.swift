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
    private var retryTask: Task<Void, Never>?
    private var filterSync = FilterSync()
    private var observers: [NSObjectProtocol] = []
    private let gate = CaptureGate(exclusions: .defaults)
    private let addresses = BrowserWindowAddresses()
    private var refresher: CoalescingRefresh?
    private var held = HeldFrames(maxFramesPerSecond: 1)
    private var deliver: (@Sendable (ScreenFrame) -> Void)?
    private let windowEvents: any WindowEventWatch = BrowserWindowEvents()

    public init() {}

    public func leftOutNote() -> String? {
        let notes = [filterSync.note, lastPlan?.leftOutNote].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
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
        filterSync.started(on: content.displays.map(\.displayID), plan: plan)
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
        retryTask?.cancel()
        retryTask = nil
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
        filterSync.reset()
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
        let startedAt = ContinuousClock.now
        guard let (content, plan) = try? await survey(), !streams.isEmpty else { return }
        let previous = lastPlan
        let byDisplay = Dictionary(uniqueKeysWithValues: streams.map { ($0.displayID, $0) })
        nonisolated(unsafe) let filters = Dictionary(
            uniqueKeysWithValues: content.displays.map {
                ($0.displayID, content.filter(for: $0, plan: plan))
            }
        )
        var sync = filterSync
        let outcome = await sync.sync(
            to: plan,
            displays: streams.map(\.displayID),
            now: ContinuousClock.now,
            gate: gate,
            exclusions: exclusions
        ) { displayID in
            guard let stream = byDisplay[displayID], let filter = filters[displayID] else {
                return false
            }
            return await stream.update(filter)
        }
        guard !streams.isEmpty else { return }
        filterSync = sync
        var appliedAt: ContinuousClock.Instant?
        var tightened = false
        switch outcome {
        case .unchanged:
            break
        case .applied:
            tightened = previous.map { plan.tightens(from: $0) } ?? true
            appliedAt = ContinuousClock.now
            lastPlan = plan
            Self.log(plan)
        case .failed(let delay):
            held.dropAll()
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
            return
        case .waiting:
            held.dropAll()
            return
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
            held.windowAppeared(at: ContinuousClock.now)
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
