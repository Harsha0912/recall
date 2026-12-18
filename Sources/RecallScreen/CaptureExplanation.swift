import Foundation
import RecallCore
import RecallStorage

package struct CaptureAttempt: Equatable, Sendable {
    package let at: Date
    package let reason: BlockReason
}

package enum CaptureExplanation {
    package static func lastAttempt(
        at time: Date,
        displayID: UInt32,
        in all: [CoverageSpan],
        hold: TimeInterval
    ) -> CaptureAttempt? {
        let spans = all.filter { $0.displayID == displayID }
        guard let here = spans.last(where: { $0.start <= time && time < $0.end }),
            here.answer == .unknown(.noRecord)
        else { return nil }
        let reach = time.addingTimeInterval(-hold)
        let known = spans.filter {
            $0.start >= reach && $0.start <= time && $0.answer != .unknown(.noRecord)
        }
        guard let latest = known.max(by: { $0.start < $1.start }),
            case .blocked(let reason) = latest.answer, reason != .paused, reason != .away
        else { return nil }
        return CaptureAttempt(at: latest.start, reason: reason)
    }
}

extension BlockReason {
    init(_ reason: ExclusionReason) {
        switch reason {
        case .blockedApp: self = .blockedApp
        case .privateWindow: self = .privateWindow
        case .blockedHost: self = .blockedSite
        case .browserURLUnavailable: self = .addressUnavailable
        case .frontWindowChanged: self = .frontChanged
        case .unidentifiedApp: self = .unidentifiedApp
        }
    }
}
