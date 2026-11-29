import Foundation
import RecallKit

/// The inputs of one endpoint as plain strings, with helpers that check
/// them and turn them into typed values.
///
/// REST query strings and MCP tool arguments both become one of these, so
/// both go through exactly the same checks.
public struct QueryParameters: Sendable {
    public var values: [String: String]
    /// The clock for relative times like `2h`. Tests pass a fixed one.
    public var now: Date

    public init(_ values: [String: String], now: Date = Date()) {
        self.values = values
        self.now = now
    }

    /// Fails on a name the endpoint does not know, so a typo like `lmit`
    /// is an error instead of being silently ignored.
    func requireOnly(_ allowed: [String]) throws {
        let unknown = values.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw APIError.badRequest(
                "Unknown parameter \(unknown.joined(separator: ", ")). "
                    + "Allowed: \(allowed.joined(separator: ", "))."
            )
        }
    }

    /// The value, or nil when it is missing or empty.
    func string(_ name: String, maxLength: Int = 200) throws -> String? {
        guard let value = values[name]?.trimmingCharacters(in: .whitespaces), !value.isEmpty
        else {
            return nil
        }
        guard value.count <= maxLength else {
            throw APIError.badRequest("\(name) is longer than \(maxLength) characters.")
        }
        return value
    }

    /// A whole number from 1 up. Values above `max` are lowered to `max`.
    func limit(default fallback: Int, max: Int) throws -> Int {
        guard let text = try string("limit") else { return fallback }
        guard let number = Int(text), number >= 1 else {
            throw APIError.badRequest("limit must be a whole number of 1 or more.")
        }
        return min(number, max)
    }

    /// One of the cases of `Choice`, such as `kind=audio`.
    func choice<Choice: RawRepresentable & CaseIterable>(_ name: String) throws -> Choice?
    where Choice.RawValue == String {
        guard let text = try string(name) else { return nil }
        guard let value = Choice(rawValue: text.lowercased()) else {
            let allowed = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw APIError.badRequest("\(name) must be one of \(allowed).")
        }
        return value
    }

    /// A time: `2026-11-28T14:30:00Z` (ISO 8601), `2026-11-28` (midnight,
    /// local time), `today`, `yesterday`, or `30m`, `2h`, `3d` ago.
    func time(_ name: String) throws -> Date? {
        guard let text = try string(name) else { return nil }
        if let date = Self.isoDate(text) ?? SinceParser.date(from: text, now: now) {
            return date
        }
        throw APIError.badRequest(
            "Cannot read \(name)=\(text). Use 2026-11-28T14:30:00Z, 2026-11-28, today, or 2h."
        )
    }

    /// `since` and `until`, with `until` defaulting to now and `since` to
    /// `defaultSpan` seconds before `until`.
    func timeRange(defaultSpan: TimeInterval) throws -> (since: Date, until: Date) {
        let until = try time("until") ?? now
        let since = try time("since") ?? until.addingTimeInterval(-defaultSpan)
        guard since < until else {
            throw APIError.badRequest("since must be before until.")
        }
        return (since, until)
    }

    private static func isoDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) {
            return date
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
