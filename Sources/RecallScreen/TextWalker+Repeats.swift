import RecallCore

extension TextWalker {
    struct Repeat {
        let index: Int
        let text: String?

        init(index: Int, text: String) {
            self.index = index
            self.text = text.utf8.count <= 200 ? text : nil
        }
    }

    struct Gap: Equatable {
        let line: Int
        let repeats: Int
    }

    private struct Row {
        let text: String
        var isKept: Bool
    }

    private static let mostBoxes = 8
    private static let layouts = [[4, 4, 4, 4, 3], [4, 4, 4, 4], [4, 6, 5], [4, 6, 4]]

    static func restoring(
        _ repeats: [Repeat],
        gaps: [Gap],
        isCut: Bool,
        in lines: [String]
    ) -> (lines: [String], gaps: [Int]) {
        guard !repeats.isEmpty else { return (lines, gaps.map(\.line)) }
        var rows: [Row] = []
        var next = 0
        for index in 0...lines.count {
            while next < repeats.count, repeats[next].index == index {
                rows.append(Row(text: repeats[next].text ?? "", isKept: false))
                next += 1
            }
            if index < lines.count {
                rows.append(Row(text: lines[index], isKept: true))
            }
        }
        keepLabels(in: &rows)
        let breaks = gaps.map { $0.line + $0.repeats }
        keepKeyMarkers(in: &rows, breaks: Set(breaks))
        keepBoxes(in: &rows, breaks: Set(breaks))
        for place in breaks + (isCut ? [rows.count] : []) {
            keepPartOfACard(around: place, in: &rows)
        }
        var places: [Int] = []
        var kept = 0
        var index = 0
        for gap in gaps {
            while index < gap.line + gap.repeats {
                if rows[index].isKept { kept += 1 }
                index += 1
            }
            if places.last != kept { places.append(kept) }
        }
        return (rows.filter(\.isKept).map(\.text), places)
    }

    private static func keepLabels(in rows: inout [Row]) {
        for index in rows.indices.dropFirst() where rows[index].isKept {
            let label = rows[index - 1].text
            guard let sign = label.last, ":=\u{FF1A}\u{FF1D}".contains(sign) else { continue }
            let start = label.count == 1 && index > 1 ? index - 2 : index - 1
            guard rows[start..<index].contains(where: { !$0.isKept }) else { continue }
            let value = String(rows[index].text.prefix(200))
            let word = String(value.prefix { !$0.isWhitespace })
            guard
                SecretChecks.looksLikeStrongPassword(word)
                    || (word.count >= 20 && SecretChecks.looksRandom(word))
            else { continue }
            let redactor = Redactor(rules: [.keyAssignment, .passwordAssignment])
            let labels = rows[start..<index].map(\.text).joined(separator: "\n")
            let alone = redactor.redact(value)
            if !redactor.redact(labels + "\n" + value).hasSuffix(alone) {
                for place in start..<index { rows[place].isKept = true }
            }
        }
    }

    private static func keepKeyMarkers(in rows: inout [Row], breaks: Set<Int>) {
        for index in rows.indices where !rows[index].isKept {
            let text = rows[index].text
            if text.hasPrefix("Private-Lines:") {
                rows[index].isKept = index + 1 < rows.count && isLongKeyRow(rows[index + 1])
            } else if text.hasPrefix("-----BEGIN ") {
                let following = rows[(index + 1)...]
                guard following.prefix(4).contains(where: isLongKeyRow) else { continue }
                let marker = following.firstIndex { $0.text.hasPrefix("-----") }
                if let marker, rows[marker].text.hasPrefix("-----END ") {
                    rows[index].isKept = true
                    rows[marker].isKept = true
                } else {
                    rows[index].isKept = marker == nil && following.allSatisfy(isKeyRow)
                }
            } else if text.hasPrefix("-----END "), index > 0, isKeyRow(rows[index - 1]) {
                rows[index].isKept =
                    isLongKeyRow(rows[index - 1])
                    || (index > 1 && isLongKeyRow(rows[index - 2]))
                    || breaks.contains(index - 1)
            }
        }
    }

    private static func isKeyRow(_ row: Row) -> Bool {
        !row.text.isEmpty
            && row.text.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0))
            }
    }

    private static func isLongKeyRow(_ row: Row) -> Bool {
        row.text.prefix(40).count == 40 && isKeyRow(row)
    }

    private static func keepBoxes(in rows: inout [Row], breaks: Set<Int>) {
        var index = 0
        while index < rows.count {
            var boxes: [Int] = []
            while index < rows.count {
                if !boxes.isEmpty, breaks.contains(index) { break }
                if isBox(rows[index].text) {
                    boxes.append(index)
                } else if boxes.isEmpty || !isSeparator(rows[index].text) {
                    break
                }
                index += 1
            }
            if boxes.isEmpty { index += 1 }
            if boxes.count >= 3, boxes.count <= mostBoxes {
                keepCards(among: boxes, in: &rows)
            }
        }
    }

    private static func keepPartOfACard(around place: Int, in rows: inout [Row]) {
        var digits: [Int] = []
        var start = place
        var known = 0
        for index in stride(from: place - 1, through: 0, by: -1) {
            let text = rows[index].text
            if isSeparator(text) { continue }
            guard isBox(text), text.count >= 3 else { break }
            digits = text.compactMap(\.wholeNumberValue) + digits
            guard digits.count <= longestPartOfACard else { break }
            if SecretChecks.startsLikeACard(digits) {
                start = index
                known = digits.count
            }
        }
        var end = place
        var following = 0
        for index in place..<rows.count {
            let text = rows[index].text
            if isSeparator(text) { continue }
            guard isBox(text), following + text.count <= longestPartOfACard else { break }
            following += text.count
            end = index + 1
            if text.count < 3 { break }
        }
        guard known + following >= shortestPartOfACard else { return }
        for index in start..<end where isBox(rows[index].text) { rows[index].isKept = true }
    }

    private static func keepCards(among boxes: [Int], in rows: inout [Row]) {
        var start = 0
        while start < boxes.count {
            let sizes = boxes[start...].map { rows[$0].text.count }
            let found = layouts.first { layout in
                guard sizes.starts(with: layout) else { return false }
                let card = boxes[start..<(start + layout.count)]
                return card.contains { !rows[$0].isKept }
                    && SecretChecks.isCardNumber(card.map { rows[$0].text }.joined())
            }
            guard let found else {
                start += 1
                continue
            }
            for box in boxes[start..<(start + found.count)] { rows[box].isKept = true }
            start += found.count
        }
    }

    private static func isBox(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 6 && text.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }

    private static func isSeparator(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 3 && text.allSatisfy { $0 == "-" || $0 == "." }
    }
}
