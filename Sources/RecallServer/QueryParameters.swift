import Foundation
import RecallKit

public struct QueryParameters: Sendable {
    public var values: [String: String]
    public var now: Date

    public init(_ values: [String: String], now: Date = Date()) {
        self.values = values
        self.now = now
    }

    func requireOnly(_ allowed: [String]) throws {
        let unknown = values.keys.filter { !allowed.contains($0) }.sorted()
        guard unknown.isEmpty else {
            let names = allowed.joined(separator: ", ")
            let known = allowed.isEmpty ? "It takes no parameters." : "Allowed: \(names)."
            throw APIError.badRequest(
                "Unknown parameter \(unknown.joined(separator: ", ")). \(known)"
            )
        }
    }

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

    func projectNames(_ name: String) throws -> [String] {
        guard let path = try string(name, maxLength: 1_000) else { return [] }
        return ProjectNames.names(for: path)
    }

    func limit(default fallback: Int, max: Int) throws -> Int {
        min(try wholeNumber("limit") ?? fallback, max)
    }

    func wholeNumber(_ name: String) throws -> Int? {
        guard let text = try string(name) else { return nil }
        guard let number = Int(text), number >= 1 else {
            throw APIError.badRequest("\(name) must be a whole number of 1 or more.")
        }
        return number
    }

    func choice<Choice: RawRepresentable & CaseIterable>(_ name: String) throws -> Choice?
    where Choice.RawValue == String {
        guard let text = try string(name) else { return nil }
        guard let value = Choice(rawValue: text.lowercased()) else {
            let allowed = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            throw APIError.badRequest("\(name) must be one of \(allowed).")
        }
        return value
    }

    func time(_ name: String) throws -> Date? {
        guard let text = try string(name) else { return nil }
        if let date = Self.date(from: text, now: now) {
            return date
        }
        throw APIError.badRequest(
            "Cannot read \(name)=\(text). "
                + "Use 2026-11-28T14:30:00Z, 2026-11-28, today, 2h, or 14:05."
        )
    }

    func timeRange(defaultSpan: TimeInterval) throws -> (since: Date, until: Date) {
        let until = try time("until") ?? now
        let since = try time("since") ?? until.addingTimeInterval(-defaultSpan)
        guard since < until else {
            throw APIError.badRequest("since must be before until.")
        }
        return (since, until)
    }

    public static func date(from text: String, now: Date = Date()) -> Date? {
        isoDate(text) ?? SinceParser.date(from: text, now: now)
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
