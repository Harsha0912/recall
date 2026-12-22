import Foundation
import RecallCore

extension TextWalker {
    enum Newest: Equatable {
        case kept(String, belowKey: Bool)
        case top
        case fits
        case notTold
    }

    static func newestText<Node: AccessibilityNode>(
        of node: Node,
        reading text: String,
        fitting room: Int
    ) -> Newest {
        guard text.utf8.count > room,
            text.trimmingCharacters(in: .whitespacesAndNewlines).count > room
        else { return .fits }
        guard var shown = node.shownCharacters() else { return .notTold }
        var text = text
        if shown.location >= text.utf16.count || shown.length > text.utf16.count - shown.location {
            guard let newer = node.value, let place = node.shownCharacters() else {
                return .notTold
            }
            (text, shown) = (newer, place)
            let trimmed = newer.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count <= room {
                return trimmed.isEmpty ? .fits : .kept(trimmed, belowKey: false)
            }
        }
        return newestRows(of: text, shown: shown, fitting: room)
    }

    static func rowsMasked(by hidden: String, in lines: [String]) -> Int {
        guard !hidden.isEmpty else { return 0 }
        var text = ""
        for line in lines where text.count < context { text += line + "\n" }
        var shown = text.prefix(context)
        let redactor = Redactor()
        let together = redactor.redact("\(hidden)\n\(shown)")
        var rows = 0
        while !shown.isEmpty {
            if rows < mostRowsMoved {
                let alone = redactor.redact(String(shown))
                if together.utf8.reversed().starts(with: alone.utf8.reversed()) { return rows }
            }
            shown = shown.drop { !isRowBreak($0) }.dropFirst()
            rows += 1
        }
        return rows
    }

    static let context = 1_000
    private static let mostRowsMoved = 200
    private static let longestKey = 30_000

    static func newestRows(
        of text: String,
        shown: NSRange,
        fitting room: Int
    ) -> Newest {
        let length = text.utf16.count
        guard room > 0, shown.length > 0, shown.location >= 0, shown.location < length
        else { return .notTold }
        let reach = min(shown.length, length - shown.location)
        guard let onScreen = Range(NSRange(location: shown.location, length: reach), in: text),
            text.distance(from: onScreen.lowerBound, to: onScreen.upperBound) <= room
        else { return .notTold }
        var end = rowEnd(at: onScreen.upperBound, in: text)
        if text.distance(from: onScreen.upperBound, to: end) > context {
            end = text[..<onScreen.upperBound].lastIndex(where: \.isWhitespace) ?? text.startIndex
        }
        guard let first = text.index(end, offsetBy: -room, limitedBy: text.startIndex),
            first > text.startIndex
        else { return end < onScreen.lowerBound ? .notTold : .top }
        guard let start = safeStart(from: first, before: end, in: text),
            let safeEnd = safeStop(at: end, after: start, in: text)
        else { return .notTold }
        let following = safeEnd < text.endIndex ? afterBreak(safeEnd, in: text) : safeEnd
        let next = text[following..<rowEnd(at: following, in: text)]
        let kept = text[start..<safeEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty
            ? .notTold : .kept(kept, belowKey: withoutLineMarkers(next).hasPrefix("-----"))
    }

    private static func safeStart(
        from first: String.Index,
        before end: String.Index,
        in text: String
    ) -> String.Index? {
        var start = first
        if !isRowBreak(text[text.index(before: start)]) {
            start = nextStart(after: start, before: end, in: text)
        }
        start = afterKey(at: start, in: text)
        let redactor = Redactor()
        for _ in 0..<mostRowsMoved {
            guard start < end else { return nil }
            let before =
                text.index(start, offsetBy: -context, limitedBy: text.startIndex) ?? text.startIndex
            let after = text.index(start, offsetBy: context, limitedBy: end) ?? end
            let alone = redactor.redact(String(text[start..<after]))
            let together = redactor.redact(String(text[before..<after]))
            if together.utf8.reversed().starts(with: alone.utf8.reversed()) {
                return start
            }
            start = nextStart(after: start, before: end, in: text)
        }
        return nil
    }

    private static func nextStart(
        after index: String.Index,
        before end: String.Index,
        in text: String
    ) -> String.Index {
        let rowEnd = min(rowEnd(at: index, in: text), end)
        guard text.distance(from: index, to: rowEnd) > context,
            let space = text[index..<rowEnd].firstIndex(where: \.isWhitespace)
        else { return min(afterBreak(rowEnd, in: text), end) }
        return text.index(after: space)
    }

    private static func afterKey(at start: String.Index, in text: String) -> String.Index {
        let earliest =
            text.index(start, offsetBy: -longestKey, limitedBy: text.startIndex) ?? text.startIndex
        let above = text[earliest..<start]
        if let begin = above.range(of: "-----BEGIN ", options: .backwards),
            text[begin.lowerBound..<rowEnd(at: begin.lowerBound, in: text)].contains("PRIVATE KEY"),
            above[begin.upperBound...].range(of: "-----END ") == nil
        {
            guard let last = text[start...].range(of: "-----END ") else { return text.endIndex }
            return afterBreak(rowEnd(at: last.upperBound, in: text), in: text)
        }
        var row = start
        while row > earliest {
            let previous = rowStart(at: text.index(before: row), in: text)
            guard previous < row else { break }
            let line = text[previous..<rowEnd(at: previous, in: text)]
            if withoutLineMarkers(line).hasPrefix("Private-Lines:") {
                var next = start
                while next < text.endIndex {
                    let end = rowEnd(at: next, in: text)
                    guard isKeyBodyLine(text[next..<end]) else { break }
                    next = afterBreak(end, in: text)
                }
                return next
            }
            guard isKeyBodyLine(line) else { break }
            row = previous
        }
        return start
    }

    private static func safeStop(
        at last: String.Index,
        after start: String.Index,
        in text: String
    ) -> String.Index? {
        let redactor = Redactor()
        var end = last
        for _ in 0..<mostRowsMoved {
            guard end > start else { return nil }
            guard end < text.endIndex else { return end }
            let before = text.index(end, offsetBy: -context, limitedBy: start) ?? start
            let after =
                text.index(end, offsetBy: context, limitedBy: text.endIndex) ?? text.endIndex
            let alone = redactor.redact(String(text[before..<end]))
            let together = redactor.redact(String(text[before..<after]))
            if together.utf8.starts(with: alone.utf8) {
                return end
            }
            let row = rowStart(at: end, in: text)
            end = row > text.startIndex ? text.index(before: row) : row
        }
        return nil
    }
}
