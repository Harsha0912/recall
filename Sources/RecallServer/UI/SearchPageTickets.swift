import CryptoKit
import Foundation

final class SearchPageTickets: @unchecked Sendable {
    static let lifetime: TimeInterval = 120
    static let maxWaiting = 20

    private var pending: [String: (expiry: Date, generation: SHA256.Digest)] = [:]
    private let lock = NSLock()

    func issue(for pageToken: String, now: Date = Date()) throws -> String {
        let ticket = try ServerToken.randomToken()
        let generation = SHA256.hash(data: Data(pageToken.utf8))
        lock.withLock {
            pending = pending.filter { $0.value.expiry > now }
            if pending.count >= Self.maxWaiting,
                let oldest = pending.min(by: { $0.value.expiry < $1.value.expiry })
            {
                pending[oldest.key] = nil
            }
            pending[ticket] = (now.addingTimeInterval(Self.lifetime), generation)
        }
        return ticket
    }

    func redeem(_ ticket: String, for pageToken: String, now: Date = Date()) -> Bool {
        lock.withLock {
            let match = pending.keys.first { RequestGuard.constantTimeEqual($0, ticket) }
            guard let match, let item = pending.removeValue(forKey: match) else {
                return false
            }
            return item.expiry > now && item.generation == SHA256.hash(data: Data(pageToken.utf8))
        }
    }
}
