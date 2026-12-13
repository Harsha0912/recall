import CoreGraphics
import Foundation

public enum UserInput {
    public static let restAfter: TimeInterval = 30

    public static func secondsSinceLast() -> TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    public static func isResting() -> Bool {
        secondsSinceLast() >= restAfter
    }
}
