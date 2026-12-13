import Foundation

public enum ErrorLineDetector {
    static let longestLine = 200

    static let httpReasons = [
        "Bad Request", "Unauthorized", "Forbidden", "Not Found", "Too Many Requests",
        "Internal Server Error", "Bad Gateway", "Service Unavailable", "Gateway Timeout",
    ]

    public static func errors(in text: String, title: String = "") -> [String] {
        let lines = [title] + text.split(whereSeparator: \.isNewline).map(String.init)
        var found: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard isError(trimmed) else { continue }
            let shown = String(withoutHomeFolder(trimmed).prefix(longestLine))
            if !found.contains(shown) { found.append(shown) }
        }
        return found
    }

    static func isError(_ line: String) -> Bool {
        line.contains(/(?:^|: )(?:[Ff]atal )?[Ee]rror: \S/)
            || line.contains(/^[\w.]*(?:Error|Exception): \S/)
            || line.contains(/^npm (?:ERR!|error)\s/)
            || isHTTPError(line)
    }

    static func isHTTPError(_ line: String) -> Bool {
        guard let match = line.firstMatch(of: /\b[45]\d\d (.*)/) else { return false }
        return httpReasons.contains { match.1.hasPrefix($0) }
    }

    static func withoutHomeFolder(_ line: String) -> String {
        line.replacing(/\/Users\/[^\/\s]+/, with: "~")
    }
}
