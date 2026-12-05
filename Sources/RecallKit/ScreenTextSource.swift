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

    private let pipeline: CapturePipeline
    private let interval: TimeInterval
    private let isTrusted: @Sendable () -> Bool
    private let onReport: @Sendable (Report) -> Void
    private let ocrPolicy: OCRFallbackPolicy?
    private var task: Task<Void, Never>?
    private var paused = false
    private var visualRecordOn = true
    private var momentCount = 0
    private var ocrCount = OCRMomentCount()
    private var lastLine = "starting"

    public init(
        pipeline: sending CapturePipeline,
        interval: TimeInterval,
        isTrusted: @escaping @Sendable () -> Bool = { AccessibilityReader.isTrusted },
        ocrPolicy: OCRFallbackPolicy? = nil,
        onReport: @escaping @Sendable (Report) -> Void = { _ in }
    ) {
        self.pipeline = pipeline
        self.interval = interval
        self.isTrusted = isTrusted
        self.ocrPolicy = ocrPolicy
        self.onReport = onReport
    }

    public func start() async throws {
        momentCount = try pipeline.momentCount()
        ocrCount.total = try pipeline.ocrMomentCount()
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
        visualRecordOn = state.recordsScreenPixels
        pipeline.readsPixels = visualRecordOn
        if !visualRecordOn {
            pipeline.ocr?.reset()
        }
    }

    public func statusLine() async -> String {
        lastLine
    }

    public func statusDetails() async -> [String] {
        guard let ocrPolicy else { return [] }
        let state =
            ocrPolicy.isOn && !visualRecordOn
            ? "off while the visual record is paused or off" : ocrPolicy.text
        return ["OCR fallback: \(state), \(ocrCount.total) moments read from pixels"]
    }

    public func discardBuffered() async {
        pipeline.forgetLastSaved()
        if let count = try? pipeline.momentCount() {
            momentCount = count
        }
        if let count = try? pipeline.ocrMomentCount() {
            ocrCount = OCRMomentCount(total: count)
        }
    }

    public func ocrMomentCount() -> Int {
        ocrCount.total
    }

    public func savedMomentCount() -> Int {
        momentCount
    }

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
            ocrCount.count(outcome)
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

struct OCRMomentCount {
    var total = 0
    private var last: (id: UUID, source: Moment.Source)?

    init(total: Int = 0) {
        self.total = total
    }

    mutating func count(_ outcome: CaptureOutcome) {
        switch outcome {
        case .saved(let moment):
            if moment.source == .ocr { total += 1 }
            last = (moment.id, moment.source)
        case .updated(let moment):
            if let last, last.id == moment.id, last.source != moment.source {
                total += moment.source == .ocr ? 1 : -1
            }
            last = (moment.id, moment.source)
        default:
            break
        }
    }
}
