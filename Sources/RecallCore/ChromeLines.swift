import Foundation

public enum ChromeLines {
    static let window = 200
    static let minimumTexts = 5
    static let maxLength = 40
    static let share = 0.6

    public static func detect(_ texts: [String]) -> Set<String> {
        let recent = texts.suffix(window)
        guard recent.count >= minimumTexts else { return [] }
        var counts: [String: Int] = [:]
        for text in recent {
            for line in Set(shortLines(text)) {
                counts[line, default: 0] += 1
            }
        }
        let needed = share * Double(recent.count)
        return Set(counts.filter { Double($0.value) >= needed }.keys)
    }

    public static func strip(_ text: String, chrome: Set<String>) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !chrome.contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n")
    }

    static func shortLines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count < maxLength }
    }
}
