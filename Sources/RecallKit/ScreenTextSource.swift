import Foundation
import RecallCore
import RecallScreen

/// The milestone 1 screen text capture, as one `CaptureSource`.
///
/// It runs `CapturePipeline.captureOnce()` every `interval` seconds on its
/// own actor, so reading another app's accessibility tree never freezes the
/// menu. While paused, or without the Accessibility permission, it skips
/// the capture. Each tick ends with one `Report` for the menu and the log.
public actor ScreenTextSource: CaptureSource {
    /// What one tick did. Never holds captured text except inside the
    /// outcome, which the app must not log.
    public enum Report: Sendable {
        case captured(CaptureOutcome, momentCount: Int)
        case paused
        case needsPermission
        case failed(String)
    }

    public nonisolated let name = "Screen text"

    private let pipeline: CapturePipeline
    private let interval: TimeInterval
    private let isTrusted: @Sendable () -> Bool
    private let onReport: @Sendable (Report) -> Void
    private var task: Task<Void, Never>?
    private var paused = false
    private var momentCount = 0
    private var lastLine = "starting"

    /// - Parameters:
    ///   - isTrusted: Whether Recall has the Accessibility permission. Tests
    ///     pass `{ true }`.
    ///   - onReport: Called after every tick, from this actor.
    public init(
        pipeline: sending CapturePipeline,
        interval: TimeInterval,
        isTrusted: @escaping @Sendable () -> Bool = { AccessibilityReader.isTrusted },
        onReport: @escaping @Sendable (Report) -> Void = { _ in }
    ) {
        self.pipeline = pipeline
        self.interval = interval
        self.isTrusted = isTrusted
        self.onReport = onReport
    }

    /// Counts the saved moments once, then captures on a loop until `stop()`.
    public func start() async throws {
        momentCount = try pipeline.momentCount()
        task?.cancel()
        task = Task { await self.runLoop() }
    }

    public func stop() async {
        task?.cancel()
        task = nil
        lastLine = "stopped"
    }

    public func apply(_ state: RecordingState) async {
        paused = state.isStopped
    }

    public func statusLine() async -> String {
        lastLine
    }

    /// After "delete the last N minutes": forget the last moment and count
    /// the moments again, so the menu does not show the old total.
    public func discardBuffered() async {
        pipeline.forgetLastSaved()
        if let count = try? pipeline.momentCount() {
            momentCount = count
        }
    }

    /// The moments saved so far, counted at start and raised on each save.
    public func savedMomentCount() -> Int {
        momentCount
    }

    /// One capture, unless paused or not permitted. Public so tests can run
    /// one tick without waiting for the loop.
    @discardableResult
    public func tick() -> Report {
        let report = captureUnlessBlocked()
        lastLine = Self.line(for: report)
        onReport(report)
        return report
    }

    private func captureUnlessBlocked() -> Report {
        if paused {
            return .paused
        }
        guard isTrusted() else {
            return .needsPermission
        }
        do {
            let outcome = try pipeline.captureOnce()
            if case .saved = outcome {
                momentCount += 1
            }
            return .captured(outcome, momentCount: momentCount)
        } catch {
            return .failed("\(error)")
        }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    private static func line(for report: Report) -> String {
        switch report {
        case .captured(_, let count): "recording, \(count) moments"
        case .paused: "paused"
        case .needsPermission: "needs Accessibility permission"
        case .failed(let message): "error: \(message)"
        }
    }
}
