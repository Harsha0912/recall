import Foundation

struct AudioSurveyCounts: Sendable {
    struct Stage: Sendable {
        var attempts = 0
        private var finished = 0
        private var elapsed: Duration = .zero

        mutating func finish(_ duration: Duration) {
            finished += 1
            elapsed += duration
        }

        var summary: String {
            let milliseconds = Int((elapsed / .milliseconds(1)).rounded())
            return "\(attempts) attempts, \(finished) finished, \(milliseconds) ms elapsed"
        }
    }

    var listing = Stage()
    var privacy = Stage()
    private var completed = 0
    private var failed = 0
    private var cancelled = 0
    private var timedOut = 0

    mutating func record<Value: Sendable>(_ outcome: SurveyOutcome<Value>) {
        switch outcome {
        case .finished: completed += 1
        case .failed(let error) where error is CancellationError: cancelled += 1
        case .failed: failed += 1
        case .timedOut: timedOut += 1
        }
    }

    var line: String {
        "system audio survey totals: listing \(listing.summary), privacy \(privacy.summary), "
            + "surveys \(completed) completed, \(failed) failed, \(cancelled) cancelled, "
            + "\(timedOut) timed out"
    }
}
