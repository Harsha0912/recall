import Foundation
import RecallCore

public enum ScreenExcerpt {
    public static let maxLines = 5
    public static let minLines = 3
    public static let lineLength = 60
    static let shortestLine = 12
    static let menuWords: Set<String> = [
        "about", "back", "bookmarks", "close", "copy", "cut", "edit", "file", "format",
        "forward", "go", "help", "history", "insert", "new", "open", "paste", "redo", "reload",
        "save", "search", "settings", "share", "tools", "undo", "view", "window",
    ]

    public static func lines(
        _ text: String,
        previous: String? = nil,
        chrome: Set<String> = []
    ) -> [String] {
        let kept = candidates(ChromeLines.strip(text, chrome: chrome))
        guard let previous else { return kept.prefix(maxLines).map(clipped) }
        let seen = Set(candidates(previous))
        let changed = kept.indices.filter { !seen.contains(kept[$0]) }
        let unchanged = kept.indices.filter { seen.contains(kept[$0]) }
        let fill = max(0, minLines - changed.count)
        let picked = Array(changed.prefix(maxLines)) + Array(unchanged.prefix(fill))
        return picked.sorted().map { clipped(kept[$0]) }
    }

    static func candidates(_ text: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard isContent(line), !seen.contains(line) else { continue }
            seen.insert(line)
            result.append(line)
        }
        return result
    }

    static func isContent(_ line: String) -> Bool {
        guard line.count >= shortestLine, line.contains(where: \.isLetter) else { return false }
        let words = line.lowercased().split(separator: " ").map(String.init)
        return !words.allSatisfy { menuWords.contains($0) }
    }

    static func clipped(_ line: String) -> String {
        guard line.count > lineLength else { return line }
        return String(line.prefix(lineLength - 1)) + "…"
    }
}
