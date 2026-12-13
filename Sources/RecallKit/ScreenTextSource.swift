import CoreGraphics
import Foundation
import RecallCore
import RecallScreen

public actor ScreenTextSource: CaptureSource {
    public enum Report: Sendable {
        case captured(CaptureOutcome, momentCount: Int)
        case paused
        case needsPermission
        case failed(String)
    }

    public nonisolated let name = "Screen text"
    public static let restAfter: TimeInterval = 30
    public static let restingInterval: TimeInterval = 10

    private let pipeline: CapturePipeline
    private let interval: TimeInterval
    private let isTrusted: @Sendable () -> Bool
    private let isAway: @Sendable () -> Bool
    private let secondsSinceInput: @Sendable () -> TimeInterval
    private let onReport: @Sendable (Report) -> Void
    private var task: Task<Void, Never>?
    private var paused = false
    private var momentCount = 0
    private var lastLine = "starting"

    public init(
        pipeline: sending CapturePipeline,
        interval: TimeInterval,
        isTrusted: @escaping @Sendable () -> Bool = { AccessibilityReader.isTrusted },
        isAway: @escaping @Sendable () -> Bool = { false },
        secondsSinceInput: @escaping @Sendable () -> TimeInterval = { 0 },
        onReport: @escaping @Sendable (Report) -> Void = { _ in }
    ) {
        self.pipeline = pipeline
        self.interval = interval
        self.isTrusted = isTrusted
        self.isAway = isAway
        self.secondsSinceInput = secondsSinceInput
        self.onReport = onReport
    }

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
        paused = !state.recordsScreen
    }

    public func statusLine() async -> String {
        lastLine
    }

    public func discardBuffered() async {
        pipeline.forgetLastSaved()
        if let count = try? pipeline.momentCount() {
            momentCount = count
        }
    }

    @discardableResult
    public func tick() -> Report {
        let report = captureUnlessBlocked()
        lastLine = Self.line(for: report)
        onReport(report)
        return report
    }

    private func captureUnlessBlocked() -> Report {
        if paused || isAway() {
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
            let report = tick()
            let wait = Self.wait(after: report, interval: interval, idleFor: secondsSinceInput())
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    public static func wait(after report: Report, interval: TimeInterval, idleFor: TimeInterval)
        -> TimeInterval
    {
        guard case .captured(.unchanged, _) = report, idleFor >= restAfter else { return interval }
        return max(interval, restingInterval)
    }

    public static func secondsSinceLastInput() -> TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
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
