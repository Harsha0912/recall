import Foundation

public enum ChromeLines {
    public static let maxLength = 40

    public static func detect(_ texts: [String]) -> Set<String> {
        var counts: [String: Int] = [:]
        for text in texts {
            for line in Set(lines(of: text)) where line.count < maxLength {
                counts[line, default: 0] += 1
            }
        }
        return Set(counts.filter { $0.value * 5 >= texts.count * 3 }.keys)
    }

    public static func strip(_ text: String, chrome: Set<String>) -> String {
        text.components(separatedBy: .newlines)
            .filter { !chrome.contains($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: "\n")
    }

    private static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
