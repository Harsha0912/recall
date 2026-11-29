import Foundation

/// How long a stream waits before trying again, in seconds.
///
/// Waits grow after each failure in a row, so a microphone that another app
/// holds is tried a few times a minute at most, never in a tight loop.
struct RetryTiming: Sendable {
    /// Wait after the input stopped by itself, such as a device change.
    var afterInterruption: TimeInterval = 1
    /// First wait after a failed start. Doubles each time, up to `longest`.
    var afterFailure: TimeInterval = 5
    var longest: TimeInterval = 60
    /// How often to look at the permission again while it is missing.
    /// Looking never shows a dialog.
    var permissionCheck: TimeInterval = 30

    static let standard = RetryTiming()

    /// The wait after `failures` failed starts in a row (1 or more).
    func delay(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(0, min(failures - 1, 10)))
        return min(longest, afterFailure * pow(2, doublings))
    }
}
