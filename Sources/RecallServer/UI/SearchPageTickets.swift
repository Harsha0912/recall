import Foundation

final class SearchPageTickets: @unchecked Sendable {
    static let lifetime: TimeInterval = 120
    static let maxWaiting = 20

    private var expiries: [String: Date] = [:]
    private let lock = NSLock()

    func issue(now: Date = Date()) throws -> String {
        let ticket = try ServerToken.randomToken()
        lock.withLock {
            expiries = expiries.filter { $0.value > now }
            if expiries.count >= Self.maxWaiting,
                let oldest = expiries.min(by: { $0.value < $1.value })
            {
                expiries[oldest.key] = nil
            }
            expiries[ticket] = now.addingTimeInterval(Self.lifetime)
        }
        return ticket
    }

    func redeem(_ ticket: String, now: Date = Date()) -> Bool {
        lock.withLock {
            let match = expiries.keys.first { RequestGuard.constantTimeEqual($0, ticket) }
            guard let match, let expiry = expiries.removeValue(forKey: match) else {
                return false
            }
            return expiry > now
        }
    }
}
