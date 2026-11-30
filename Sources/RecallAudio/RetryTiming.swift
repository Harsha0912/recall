import Foundation

struct RetryTiming: Sendable {
    var afterInterruption: TimeInterval = 1
    var afterFailure: TimeInterval = 5
    var longest: TimeInterval = 60
    var permissionCheck: TimeInterval = 30

    static let standard = RetryTiming()

    func delay(afterFailures failures: Int) -> TimeInterval {
        let doublings = Double(max(0, min(failures - 1, 10)))
        return min(longest, afterFailure * pow(2, doublings))
    }
}
