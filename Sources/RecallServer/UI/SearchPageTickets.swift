import Foundation

/// One-time tickets that hand the server token to a browser tab without the
/// token ever appearing in a URL.
///
/// `recall ui` (or the menu) asks for a ticket and opens
/// `/ui/#ticket=<ticket>`. The page trades the ticket for the token with
/// `POST /v1/ui/session` and keeps the token in the tab's sessionStorage.
/// Browsers save every address they open in their history, and may sync it
/// to the cloud, so a ticket that works once, for two minutes, is all that
/// ever lands there. DECISIONS.md has the reasoning.
final class SearchPageTickets: @unchecked Sendable {
    /// How long a ticket works after it is made.
    static let lifetime: TimeInterval = 120
    /// The most unused tickets kept at once. The oldest goes first.
    static let maxWaiting = 20

    private var expiries: [String: Date] = [:]
    private let lock = NSLock()

    /// A new random ticket, as long and as random as the token.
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

    /// True once for a ticket that was issued and has not expired. The
    /// ticket is used up either way.
    func redeem(_ ticket: String, now: Date = Date()) -> Bool {
        lock.withLock {
            // Compare against every waiting ticket in constant time, so the
            // time a guess takes says nothing about how close it was.
            let match = expiries.keys.first { RequestGuard.constantTimeEqual($0, ticket) }
            guard let match, let expiry = expiries.removeValue(forKey: match) else {
                return false
            }
            return expiry > now
        }
    }
}
