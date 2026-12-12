import Foundation

extension RedactionRule {
    public static let cardNumber = RedactionRule(
        name: "Payment card number",
        label: "card",
        regex: #"(?<![0-9])[0-9]{3,19}(?:[\s .\-]{1,8}[0-9]{3,19})*"#
            + #"(?:[\s .\-]{1,8}[0-9]{1,2})?(?![0-9])"#,
        secretParts: CardNumberFinder.cardRanges
    )
}

enum CardNumberFinder {
    private static let narrowGapLimit = 3
    private static let cardLayouts: Set<[Int]> = [
        [4, 4, 4, 4], [4, 6, 5], [4, 6, 4], [4, 4, 4, 4, 3],
    ]

    private struct DigitGroup {
        var range: Range<String.Index>
        var digits: [Int]
        var followsWideGap: Bool
        var followsLineBreak: Bool
    }

    @Sendable static func cardRanges(in candidate: String) -> [Range<String.Index>] {
        let groups = digitGroups(in: candidate)
        var found: [Range<String.Index>] = []
        var start = 0
        while start < groups.count {
            if var end = longestCard(startingAt: start, in: groups) {
                var later = start + 1
                while later <= end {
                    if let laterEnd = longestCard(startingAt: later, in: groups), laterEnd > end {
                        end = laterEnd
                    }
                    later += 1
                }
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
        var crossesLineBreak = false
        var hasShortGroupBeforeEnd = false
        var best: Int?
        for end in start..<groups.count {
            if end > start {
                crossesWideGap = crossesWideGap || groups[end].followsWideGap
                crossesLineBreak = crossesLineBreak || groups[end].followsLineBreak
                let wrappedStart = end - 1 == start && groups[end].followsLineBreak
                let short = groups[end - 1].digits.count < 4 && !wrappedStart
                hasShortGroupBeforeEnd = hasShortGroupBeforeEnd || short
            }
            digits += groups[end].digits
            if digits.count > 19 {
                break
            }
            let coversWholeRun = start == 0 && end >= lastNeededGroup(in: groups)
            let hasCardGroups = !crossesLineBreak || !hasShortGroupBeforeEnd
            let trailsOneColumn =
                start == 0 && end + 2 == groups.count && !crossesLineBreak
                && groups[start...end].map(\.digits.count) == [4, 4, 4, 4]
            if SecretChecks.isCardNumber(digits: digits)
                && (!crossesWideGap || coversWholeRun || trailsOneColumn
                    || (!crossesLineBreak && standsApart(start...end, in: groups)))
                && hasCardGroups
            {
                best = end
            }
        }
        return best
    }

    private static func standsApart(_ card: ClosedRange<Int>, in groups: [DigitGroup]) -> Bool {
        let opensAlone =
            card.lowerBound == 0 || isApart(groups[card.lowerBound - 1], groups[card.lowerBound])
        let closesAlone =
            card.upperBound + 1 == groups.count
            || isApart(groups[card.upperBound], groups[card.upperBound + 1])
        return opensAlone && closesAlone && cardLayouts.contains(groups[card].map(\.digits.count))
    }

    private static func isApart(_ first: DigitGroup, _ second: DigitGroup) -> Bool {
        (second.followsWideGap || second.followsLineBreak)
            && first.digits.count != second.digits.count
    }

    private static func lastNeededGroup(in groups: [DigitGroup]) -> Int {
        let hasShortLastGroup = groups.count > 1 && groups[groups.count - 1].digits.count < 4
        return groups.count - (hasShortLastGroup ? 2 : 1)
    }

    private static func digitGroups(in text: String) -> [DigitGroup] {
        var groups: [DigitGroup] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index].isASCII, let first = text[index].wholeNumberValue else {
                index = text.index(after: index)
                continue
            }
            let separator = groups.last.map { text[$0.range.upperBound..<index] } ?? ""
            var group = DigitGroup(
                range: index..<index,
                digits: [first],
                followsWideGap: separator.count > narrowGapLimit,
                followsLineBreak: separator.contains { $0.isNewline }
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
