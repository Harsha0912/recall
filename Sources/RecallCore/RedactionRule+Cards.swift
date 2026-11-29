import Foundation

extension RedactionRule {
    /// Payment card numbers, the way people and web pages write them.
    ///
    /// The regex finds a run of digit groups of 3 to 19 digits, joined by up
    /// to 3 separator characters: spaces, non-breaking spaces, line breaks,
    /// dots or dashes. That covers `4242.4242.4242.4242`, `4242 - 4242 - ...`
    /// and a checkout form whose four boxes the text walker joins with line
    /// breaks. `(?<![0-9])` and `(?![0-9])` stand in for `\b`, so a number
    /// glued to a word (`card4242...`) still counts.
    ///
    /// `CardNumberFinder` then masks only the groups that form a real card:
    /// 13 to 19 digits that start like a card and pass the Luhn check.
    public static let cardNumber = RedactionRule(
        name: "Payment card number",
        label: "card",
        regex: #"(?<![0-9])[0-9]{3,19}(?:[\s .\-]{1,3}[0-9]{3,19})*(?![0-9])"#,
        secretParts: CardNumberFinder.cardRanges
    )
}

/// Picks the card numbers out of a run of digit groups.
///
/// A run can hold more than a card, such as `4242 4242 4242 4242 123` with
/// the security code after it. We try each group as a start and take the
/// longest stretch of whole groups that is a valid card. Groups are never
/// split, so a long column of numbers only matches where whole cells line up
/// into a valid card.
enum CardNumberFinder {
    /// One run of digits inside the candidate.
    private struct DigitGroup {
        var range: Range<String.Index>
        var digits: [Int]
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

    /// The last group of the longest valid card that starts at `start`.
    private static func longestCard(startingAt start: Int, in groups: [DigitGroup]) -> Int? {
        var digits: [Int] = []
        var best: Int?
        for end in start..<groups.count {
            digits += groups[end].digits
            if digits.count > 19 {
                break
            }
            if SecretChecks.isCardNumber(digits: digits) {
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
            var group = DigitGroup(range: index..<index, digits: [first])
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
