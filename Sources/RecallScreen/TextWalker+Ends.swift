import Foundation
import RecallCore

extension TextWalker {
    enum End: Equatable {
        case whole
        case betweenRows
        case inRow(belowKey: Bool)
    }

    private static let longRow = 1_000
    private static let stepBack = 200
    private static let mostSteps = 10
    static let longestPartOfACard = 18
    static let shortestPartOfACard = 7
    private static let longestSearch = 60
    private static let longestSeparator = 8

    private typealias Position = String.Index
    private typealias Group = (range: Range<Position>, digits: [Int])

    static func isRowBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    static func wholeRows(of text: String, fitting room: Int) -> (kept: String?, belowKey: Bool) {
        let cut = text.index(text.startIndex, offsetBy: room)
        let start =
            isRowBreak(text[cut]) ? text.index(after: cut) : rowStart(at: cut, in: text)
        let row = text[start..<rowEnd(at: start, in: text)]
        if cut > start, text.distance(from: start, to: cut) > longRow {
            let space =
                text[cut].isWhitespace ? cut : row[..<cut].lastIndex(where: \.isWhitespace)
            if let space, let safe = safeEnd(in: row, before: space) {
                return (String(text[..<safe]), false)
            }
        }
        let kept = withoutTrailingSpace(text[..<start])
        return (
            kept.isEmpty ? nil : String(kept),
            withoutLineMarkers(row).hasPrefix("-----")
        )
    }

    static func finishedText(_ lines: [String], gaps: [Int], end: End, skipsMarks: Bool = false)
        -> String
    {
        if gaps.isEmpty && end == .whole {
            return lines.joined(separator: "\n")
        }
        var lines = lines
        dropLastRow(from: &lines, end: end)
        var starts: [Int] = []
        var length = 0
        for line in lines {
            starts.append(length)
            length += line.utf8.count + 1
        }
        var text = lines.joined(separator: "\n")
        text.makeContiguousUTF8()
        var drops: [Range<Position>] = []
        var floor = text.startIndex
        let places = gaps.map { gap in
            gap < starts.count
                ? text.utf8.index(text.startIndex, offsetBy: starts[gap]) : text.endIndex
        }
        for (index, place) in places.enumerated() {
            let next = index + 1 < places.count ? places[index + 1] : text.endIndex
            drops += keyRowsBefore(place, after: floor, in: text, skipsMarks: skipsMarks)
            drops += keyRowsAfter(place, before: next, in: text, skipsMarks: skipsMarks)
            drops += valueRow(after: place, in: text)
            drops += numberRows(around: place, in: text)
            floor = place
        }
        if end != .whole {
            drops += numberRows(around: text.endIndex, in: text)
            drops += keyRowsBefore(
                text.endIndex,
                after: floor,
                in: text,
                skipsMarks: skipsMarks
            )
        }
        text = removing(drops, from: text)
        if end != .whole {
            var rows = [text]
            dropUnfinishedKeyTail(from: &rows)
            text = rows.joined(separator: "\n")
        }
        return text
    }

    private static func dropLastRow(from lines: inout [String], end: End) {
        if end == .whole || end == .inRow(belowKey: false) { return }
        while let last = lines.popLast() {
            let start = rowStart(at: last.endIndex, in: last)
            let row = last[start...]
            let isBlank = row.allSatisfy(\.isWhitespace)
            let bare = withoutLineMarkers(row)
            let isEndLine = bare.hasPrefix("-----END ") && bare.hasSuffix("-----")
            let isOutsideKey = end == .inRow(belowKey: true) && !isKeyBodyLine(row)
            if !isBlank && (isEndLine || isOutsideKey || row.count > longRow) {
                lines.append(last)
                return
            }
            let rows = withoutTrailingSpace(last[..<start])
            if !rows.isEmpty { lines.append(String(rows)) }
            if !isBlank { return }
        }
    }

    private static func safeEnd(in row: Substring, before cut: Position) -> Position? {
        let redactor = Redactor()
        var end = cut
        for _ in 0..<mostSteps {
            let start =
                row.index(end, offsetBy: -longRow, limitedBy: row.startIndex) ?? row.startIndex
            let next = row.index(end, offsetBy: longRow, limitedBy: row.endIndex) ?? row.endIndex
            let part = redactor.redact(String(row[start..<end]))
            let whole = redactor.redact(String(row[start..<next]))
            if whole.utf8.starts(with: part.utf8) {
                return end
            }
            guard let back = row.index(end, offsetBy: -stepBack, limitedBy: row.startIndex),
                let space = row[..<back].lastIndex(where: \.isWhitespace)
            else { return nil }
            end = space
        }
        return nil
    }

    private static func keyRowsBefore(
        _ place: Position,
        after floor: Position,
        in text: String,
        skipsMarks: Bool
    ) -> [Range<Position>] {
        var end = place
        var width = 0
        var count = 0
        var start: Position?
        var marks = 0
        while end > floor {
            let previous = rowStart(at: text.index(before: end), in: text)
            let row = rowToJudge(
                text[previous..<rowEnd(at: previous, in: text)],
                skipsMarks: skipsMarks
            )
            if skipsMarks, isLineMark(row), marks < mostLineMarks {
                marks += 1
                end = previous
                continue
            }
            marks = 0
            guard isKeyBodyLine(row) else { break }
            let length = withoutLineMarkers(row).count
            if count == 0 || (count == 1 && length > width) {
                width = length
                if isKeyLength(row) { start = previous } else if count == 1 { break }
            } else if start != nil, length == width {
                start = previous
            } else {
                break
            }
            count += 1
            end = previous
        }
        return start.map { [$0..<place] } ?? []
    }

    private static func keyRowsAfter(
        _ place: Position,
        before ceiling: Position,
        in text: String,
        skipsMarks: Bool
    ) -> [Range<Position>] {
        var end = place
        var next = place
        var width = 0
        var marks = 0
        while next < ceiling {
            let rowEnd = rowEnd(at: next, in: text)
            let row = rowToJudge(text[next..<rowEnd], skipsMarks: skipsMarks)
            if skipsMarks, isLineMark(row), marks < mostLineMarks, rowEnd < text.endIndex {
                marks += 1
                next = afterBreak(rowEnd, in: text)
                continue
            }
            marks = 0
            guard isKeyBodyLine(row), width > 0 || isKeyLength(row) else { break }
            let length = withoutLineMarkers(row).count
            guard width == 0 || length <= width else { break }
            next = afterBreak(rowEnd, in: text)
            end = next
            if width > 0, length < width { break }
            width = length
        }
        return end > place ? [place..<end] : []
    }

    private static func rowToJudge(_ row: Substring, skipsMarks: Bool) -> Substring {
        guard skipsMarks else { return row }
        let row = row.drop(while: \.isWhitespace)
        return row.first == "-" ? row.dropFirst() : row
    }

    private static let mostLineMarks = 3

    private static func isLineMark(_ row: Substring) -> Bool {
        let mark = row.trimmingCharacters(in: .whitespaces)
        return mark.count <= 7
            && mark.allSatisfy { $0.isASCII && ($0.isNumber || "+-|:".contains($0)) }
    }

    private static func valueRow(after gap: Position, in text: String) -> [Range<Position>] {
        var place = gap
        var end = rowEnd(at: place, in: text)
        var row = text[place..<end].trimmingCharacters(in: .whitespaces)
        while row.count == 1, ":=\u{FF1A}\u{FF1D}".contains(row), end < text.endIndex {
            place = afterBreak(end, in: text)
            end = rowEnd(at: place, in: text)
            row = text[place..<end].trimmingCharacters(in: .whitespaces)
        }
        guard let last = row.last, last != ":", last != "=", !isKeyMarker(at: place, in: text)
        else { return [] }
        let word = String(row.prefix { !$0.isWhitespace })
        let isValue =
            (word == row && SecretChecks.looksLikeStrongPassword(word))
            || (word.count >= 20 && SecretChecks.looksRandom(word))
        let isOption =
            row.hasPrefix("-") && row.dropFirst().first.map { $0 == "-" || $0.isLetter } == true
        return isValue || isOption ? [place..<afterBreak(end, in: text)] : []
    }

    private static func numberRows(around place: Position, in text: String) -> [Range<Position>] {
        let before = groups(before: place, in: text)
        let after = groups(after: place, in: text)
        var digits: [Int] = []
        var start: Position?
        var known = 0
        for group in before {
            digits = group.digits + digits
            if digits.count > longestPartOfACard { break }
            if SecretChecks.startsLikeACard(digits) {
                start = group.range.lowerBound
                known = digits.count
            }
        }
        var end: Position?
        var following = 0
        for group in after {
            if following + group.digits.count > longestPartOfACard { break }
            following += group.digits.count
            end = group.range.upperBound
        }
        guard known + following >= shortestPartOfACard,
            let first = start ?? after.first?.range.lowerBound,
            let last = end ?? before.first?.range.upperBound,
            let searchStart = before.last?.range.lowerBound ?? after.first?.range.lowerBound,
            let searchEnd = after.last?.range.upperBound ?? before.first?.range.upperBound
        else { return [] }
        let cards = cards(in: searchStart..<searchEnd, of: text)
        var range = first..<last
        var drop = rows(covering: range, in: text)
        while let card = cards.first(where: {
            $0.overlaps(drop)
                && ($0.lowerBound < drop.lowerBound || $0.upperBound > drop.upperBound)
        }) {
            range =
                min(card.lowerBound, range.lowerBound)..<max(card.upperBound, range.upperBound)
            drop = rows(covering: range, in: text)
        }
        return [drop]
    }

    private static func cards(
        in range: Range<Position>,
        of text: String
    ) -> [Range<Position>] {
        let run = String(text[range])
        let place = { (index: Position) in
            text.utf8.index(
                range.lowerBound,
                offsetBy: run.utf8.distance(from: run.startIndex, to: index)
            )
        }
        return RedactionRule.cardNumber.secretParts(run).map {
            place($0.lowerBound)..<place($0.upperBound)
        }
    }

    private static func groups(before place: Position, in text: String) -> [Group] {
        var groups: [Group] = []
        var index = place
        var total = 0
        while total < longestSearch {
            var separators = 0
            while index > text.startIndex, isSeparator(text[text.index(before: index)]) {
                index = text.index(before: index)
                separators += 1
                if separators > longestSeparator { return groups }
            }
            let end = index
            var digits: [Int] = []
            while index > text.startIndex, let digit = digit(text[text.index(before: index)]) {
                index = text.index(before: index)
                digits.append(digit)
                if digits.count > 19 { return groups }
            }
            guard digits.count >= 3 else { return groups }
            groups.append((index..<end, digits.reversed()))
            total += digits.count
        }
        return groups
    }

    private static func groups(after place: Position, in text: String) -> [Group] {
        var groups: [Group] = []
        var index = place
        var total = 0
        while total < longestSearch {
            var separators = 0
            while index < text.endIndex, isSeparator(text[index]) {
                index = text.index(after: index)
                separators += 1
                if separators > longestSeparator { return groups }
            }
            let start = index
            var digits: [Int] = []
            while index < text.endIndex, let digit = digit(text[index]) {
                index = text.index(after: index)
                digits.append(digit)
                if digits.count > 19 { return groups }
            }
            guard !digits.isEmpty else { return groups }
            groups.append((start..<index, digits))
            if digits.count < 3 { return groups }
            total += digits.count
        }
        return groups
    }

    private static func rows(
        covering range: Range<Position>,
        in text: String
    ) -> Range<Position> {
        var start = rowStart(at: range.lowerBound, in: text)
        if text.distance(from: start, to: range.lowerBound) > longRow {
            let row = text[start..<rowEnd(at: start, in: text)]
            start = safeEnd(in: row, before: range.lowerBound) ?? start
        }
        let end = rowEnd(at: range.upperBound, in: text)
        let isLong = text.distance(from: range.upperBound, to: end) > longRow
        return
            start..<(isLong ? range.upperBound : max(range.upperBound, afterBreak(end, in: text)))
    }

    private static func removing(_ drops: [Range<Position>], from text: String) -> String {
        guard !drops.isEmpty else { return text }
        let redactor = Redactor()
        var kept = ""
        var index = text.startIndex
        let sorted = drops.sorted { $0.lowerBound < $1.lowerBound }
        var next = 0
        while next < sorted.count {
            let start = max(index, sorted[next].lowerBound)
            var end = max(index, sorted[next].upperBound)
            next += 1
            kept += text[index..<start]
            while true {
                while next < sorted.count, sorted[next].lowerBound <= end {
                    end = max(end, sorted[next].upperBound)
                    next += 1
                }
                guard end < text.endIndex, !isKeyMarker(at: end, in: text),
                    hidesFollowingText(start..<end, in: text, redactor: redactor)
                else { break }
                end = afterBreak(rowEnd(at: end, in: text), in: text)
            }
            if let last = kept.last, !isRowBreak(last) { kept += "\n" }
            index = end
        }
        kept += text[index...]
        return String(withoutTrailingSpace(kept[...]))
    }

    private static func hidesFollowingText(
        _ drop: Range<Position>,
        in text: String,
        redactor: Redactor
    ) -> Bool {
        let start =
            text.index(drop.upperBound, offsetBy: -longRow, limitedBy: drop.lowerBound)
            ?? drop.lowerBound
        let end =
            text.index(drop.upperBound, offsetBy: longRow, limitedBy: text.endIndex)
            ?? text.endIndex
        let following = redactor.redact(String(text[drop.upperBound..<end]))
        let together = redactor.redact(String(text[start..<end]))
        return !together.utf8.reversed().starts(with: following.utf8.reversed())
    }

    private static func isKeyMarker(at index: Position, in text: String) -> Bool {
        withoutLineMarkers(text[index..<rowEnd(at: index, in: text)]).hasPrefix("-----")
    }

    static func rowStart(at index: String.Index, in text: String) -> String.Index {
        text[..<index].lastIndex(where: isRowBreak).map(text.index(after:)) ?? text.startIndex
    }

    static func rowEnd(at index: String.Index, in text: String) -> String.Index {
        text[index...].firstIndex(where: isRowBreak) ?? text.endIndex
    }

    static func afterBreak(_ index: String.Index, in text: String) -> String.Index {
        index < text.endIndex ? text.index(after: index) : index
    }

    private static func withoutTrailingSpace(_ text: Substring) -> Substring {
        text.lastIndex { !$0.isWhitespace }.map { text[...$0] } ?? text.prefix(0)
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character == "." || character == "-"
    }

    private static func digit(_ character: Character) -> Int? {
        character.isASCII ? character.wholeNumberValue : nil
    }
}
