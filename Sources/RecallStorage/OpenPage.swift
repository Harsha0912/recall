import Foundation

struct SavedPage {
    let rowID: Int64
    let id: String
    let timestamp: Date
    var end: Date
    let appName: String
    let bundleID: String
    let title: String
    let url: String?
    let text: String

    var isEmptied: Bool { title.isEmpty && url == nil && text.isEmpty }

    func isSamePage(as other: SavedPage) -> Bool {
        bundleID == other.bundleID && isSamePage(title: other.title, url: other.url)
    }

    func isSamePage(title otherTitle: String, url otherURL: String?) -> Bool {
        Self.address(url) == Self.address(otherURL) && Self.plain(title) == Self.plain(otherTitle)
    }

    private static let editedMarks = [
        " (Edited)", " — Edited", " – Edited", " - Edited", " •", " ●", " *", "*",
    ]
    private static let editedLeads = ["● ", "• ", "* ", "*"]

    static func plain(_ title: String) -> String {
        var title = title
        if let mark = editedMarks.first(where: title.hasSuffix) {
            title.removeLast(mark.count)
        } else if let mark = editedLeads.first(where: title.hasPrefix) {
            title.removeFirst(mark.count)
        }
        return title
    }

    static func address(_ url: String?) -> String? {
        guard let url, let hash = url.firstIndex(of: "#") else { return url }
        let place = url[url.index(after: hash)...]
        let isRoute = place.contains { "/!=?&".contains($0) }
        return isRoute ? url : String(url[..<hash])
    }
}

struct OpenPage {
    static let longestCopyAge: TimeInterval = 60 * 60
    static let fewestWordsInChangedCopy = 2
    static let fewestLinesToOverlookOne = 10
    static let fewestParagraphCharacters = 200

    private(set) var pages: [SavedPage]
    private let shown: SavedPage
    private var opened: Date
    private var lines: [Substring: Int]
    private var overlooked: Substring?

    init(_ newest: SavedPage) {
        pages = [newest]
        shown = newest
        opened = newest.timestamp
        lines = Self.lines(of: newest.text)
    }

    init?(_ earlier: SavedPage, seenAgainAs shown: SavedPage) {
        pages = []
        self.shown = shown
        opened = earlier.end
        lines = Self.lines(of: shown.text)
        guard add(copyIfHeld: earlier) else { return nil }
        opened = earlier.timestamp
    }

    mutating func add(part: SavedPage) {
        pages.append(part)
        opened = part.timestamp
        lines.merge(Self.lines(of: part.text), uniquingKeysWith: +)
    }

    mutating func add(copyIfHeld earlier: SavedPage) -> Bool {
        guard !earlier.isEmptied, shown.isSamePage(as: earlier),
            opened.timeIntervalSince(earlier.end) <= Self.longestCopyAge
        else { return false }
        let counted = Self.lines(of: earlier.text)
        let old = Set(counted.keys)
        let missing = old.filter { lines[$0, default: 0] < counted[$0, default: 0] }
        if earlier.text != shown.text, !old.isEmpty {
            let words = earlier.text.split(whereSeparator: \.isWhitespace)
            guard words.count >= Self.fewestWordsInChangedCopy else { return false }
        }
        if !missing.isEmpty {
            guard missing.count <= max(1, old.count / 10) else { return false }
            let added = Set(lines.keys).subtracting(old)
            let phrases = added.map { Self.phrase($0) }
            let own = missing.filter { line in
                let phrase = Self.phrase(line)
                return !phrases.contains { $0.contains(phrase) }
            }
            if let line = own.first {
                guard own.count == 1, overlooked == nil || overlooked == line,
                    canOverlook(line, among: old, added: added)
                else { return false }
                overlooked = line
            }
        }
        pages.append(earlier)
        return true
    }

    private func canOverlook(
        _ line: Substring,
        among old: Set<Substring>,
        added: Set<Substring>
    ) -> Bool {
        guard let changed = added.map({ Self.changed(line, into: $0) }).min() else { return false }
        if old.count >= Self.fewestLinesToOverlookOne {
            return changed * 4 <= line.count && changed * 10 <= old.reduce(0) { $0 + $1.count }
        }
        return line.count >= Self.fewestParagraphCharacters && changed * 10 <= line.count
    }

    private static func changed(_ line: Substring, into later: Substring) -> Int {
        let start = zip(line, later).prefix { $0 == $1 }.count
        let end = zip(line.reversed(), later.reversed()).prefix { $0 == $1 }.count
        return max(line.count, later.count) - min(start + end, line.count, later.count)
    }

    private static func phrase(_ line: Substring) -> String {
        " " + line.split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
    }

    static func lines(of text: String) -> [Substring: Int] {
        var lines: [Substring: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.firstIndex(where: { !$0.isWhitespace }),
                let last = line.lastIndex(where: { !$0.isWhitespace })
            else { continue }
            lines[line[first...last], default: 0] += 1
        }
        return lines
    }
}
