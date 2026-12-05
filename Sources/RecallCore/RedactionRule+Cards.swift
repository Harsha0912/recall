import Foundation

extension RedactionRule {
    public static let cardNumber = RedactionRule(
        name: "Payment card number",
        label: "card",
        regex: #"(?<![0-9])[0-9]{3,19}(?:[\s .\-]{1,8}[0-9]{3,19})*(?![0-9])"#,
        secretParts: CardNumberFinder.cardRanges
    )
}

enum CardNumberFinder {
    private static let narrowGapLimit = 3

    private struct DigitGroup {
        var range: Range<String.Index>
        var digits: [Int]
        var followsWideGap: Bool
    }

    @Sendable static func cardRanges(in candidate: String) -> [Range<String.Index>] {
        let groups = digitGroups(in: candidate)
        var found: [Range<String.Index>] = []
        var start = 0
        while start < groups.count {
            if let end = longestCard(startingAt: start, in: groups) {
                found.append(groups[start].range.lowerBound..<groups[end].range.upperBound)
                start = end + 1
            } else {
                start += 1
            }
        }
        return found
    }

    private static func longestCard(startingAt start: Int, in groups: [DigitGroup]) -> Int? {
        var digits: [Int] = []
        var crossesWideGap = false
        var best: Int?
        for end in start..<groups.count {
            if end > start && groups[end].followsWideGap {
                crossesWideGap = true
            }
            digits += groups[end].digits
            if digits.count > 19 {
                break
            }
            let coversWholeRun = start == 0 && end == groups.count - 1
            if SecretChecks.isCardNumber(digits: digits) && (!crossesWideGap || coversWholeRun) {
                best = end
            }
        }
        return best
    }

    private static func digitGroups(in text: String) -> [DigitGroup] {
        var groups: [DigitGroup] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index].isASCII, let first = text[index].wholeNumberValue else {
                index = text.index(after: index)
                continue
            }
            let gap = groups.last.map { text.distance(from: $0.range.upperBound, to: index) } ?? 0
            var group = DigitGroup(
                range: index..<index,
                digits: [first],
                followsWideGap: gap > narrowGapLimit
            )
            var end = text.index(after: index)
            while end < text.endIndex, text[end].isASCII, let digit = text[end].wholeNumberValue {
                group.digits.append(digit)
                end = text.index(after: end)
            }
            group.range = index..<end
            groups.append(group)
            index = end
        }
        return groups
    }
}
