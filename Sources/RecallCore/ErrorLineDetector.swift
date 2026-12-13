import Foundation

public enum ErrorLineDetector {
    static let longestLine = 200

    static let httpReasons = [
        "Bad Request", "Unauthorized", "Forbidden", "Not Found", "Too Many Requests",
        "Internal Server Error", "Bad Gateway", "Service Unavailable", "Gateway Timeout",
    ]

    public static func errors(in text: String, title: String = "") -> [String] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var found: [String] = isHTTPError(title) ? [shown(title)] : []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard isError(trimmed) else { continue }
            let kept = shown(trimmed)
            if !found.contains(kept) { found.append(kept) }
        }
        return found
    }

    static func isError(_ line: String) -> Bool {
        line.contains(/(?:^|: )(?:[Ff]atal )?[Ee]rror: \S/)
            || line.contains(/^(?:Uncaught (?:\(in promise\) )?)?[\w.]*(?:Error|Exception): \S/)
            || line.contains(/^npm (?:ERR!|error)\s/)
    }

    static func isHTTPError(_ line: String) -> Bool {
        guard let match = line.firstMatch(of: /\b[45]\d\d (.*)/) else { return false }
        return httpReasons.contains { match.1.hasPrefix($0) }
    }

    static func shown(_ line: String) -> String {
        String(line.replacing(/\/Users\/[^\/\s]+/, with: "~").prefix(longestLine))
    }
}
