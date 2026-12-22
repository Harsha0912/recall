import Foundation

public enum ErrorLineDetector {
    static let longestLine = 200

    static let httpReasons = [
        "Bad Request", "Unauthorized", "Forbidden", "Not Found", "Too Many Requests",
        "Internal Server Error", "Bad Gateway", "Service Unavailable", "Gateway Timeout",
    ]

    static let markers = ["rror: ", "Exception: ", "npm ERR!", "npm error"]

    public static func errors(in text: String, title: String = "") -> [String] {
        var found: [String] = isHTTPError(title) ? [shown(title)] : []
        guard mightHaveError(text) else { return found }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard isError(trimmed) else { continue }
            let kept = shown(trimmed)
            if !found.contains(kept) { found.append(kept) }
        }
        return found
    }

    static func mightHaveError(_ text: String) -> Bool {
        holdsMarkerBytes(text) && markers.contains { text.contains($0) }
    }

    private static let markerBytes = markers.map { Array($0.utf8) }

    private static func holdsMarkerBytes(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            markerBytes.contains { marker in
                memmem(bytes.baseAddress, bytes.count, marker, marker.count) != nil
            }
        }
    }

    static func isError(_ line: String) -> Bool {
        guard mightHaveError(line) else { return false }
        return line.contains(/(?:^|: )(?:[Ff]atal )?[Ee]rror: \S/)
            || line.contains(/^(?:Uncaught (?:\(in promise\) )?)?[\w.]*(?:Error|Exception): \S/)
            || line.contains(/^npm (?:ERR!|error)\s/)
    }

    static func isHTTPError(_ line: String) -> Bool {
        guard line.utf8.contains(where: { $0 == UInt8(ascii: "4") || $0 == UInt8(ascii: "5") })
        else { return false }
        guard let match = line.firstMatch(of: /\b[45]\d\d (.*)/) else { return false }
        return httpReasons.contains { match.1.hasPrefix($0) }
    }

    static func shown(_ line: String) -> String {
        String(line.replacing(/\/Users\/[^\/\s]+/, with: "~").prefix(longestLine))
    }
}
