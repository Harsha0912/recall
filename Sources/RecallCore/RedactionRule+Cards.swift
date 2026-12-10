import Foundation

extension RedactionRule {
    /// Payment card numbers, the way people and web pages write them.
    ///
    /// The regex finds a run of digit groups, joined by up to 8 separator
    /// characters: spaces, tabs, non-breaking spaces, line breaks, dots or
    /// dashes. Groups have 3 to 19 digits, except that the last group may
    /// have 1 or 2 when it sits at most 3 characters after the one before,
    /// so a 17 or 18 digit card printed as `4-4-4-4-1` or `4-4-4-4-2` keeps
    /// its short last group, while a padded card followed far off by a
    /// month or a count still uses every group in its run. That covers
    /// `4242.4242.4242.4242`,
    /// `4242 - 4242 - ...`, groups spread out with wide padding the way PDFs
    /// and screen text often lay them out, and a checkout form whose four
    /// boxes the text walker joins with line breaks. `(?<![0-9])` and
    /// `(?![0-9])` stand in for `\b`, so a number glued to a word
    /// (`card4242...`) still counts.
    ///
    /// `CardNumberFinder` then masks only the groups that form a real card:
    /// 13 to 19 digits that start like a card and pass the Luhn check.
    public static let cardNumber = RedactionRule(
        name: "Payment card number",
        label: "card",
        regex: #"(?<![0-9])[0-9]{3,19}(?:[\s .\-]{1,8}[0-9]{3,19})*"#
            + #"(?:[\s .\-]{1,3}[0-9]{1,2})?(?![0-9])"#,
        secretParts: CardNumberFinder.cardRanges
    )
}

/// Picks the card numbers out of a run of digit groups.
///
/// A run can hold more than a card, such as `4242 4242 4242 4242 123` with
/// the security code after it. We try each group as a start and take the
/// longest stretch of whole groups that is a valid card, widened to any card
/// that starts inside that stretch and reaches further. Groups are never split, so a
/// long column of numbers only matches where whole cells line up into a
/// valid card.
///
/// A card whose groups sit more than 3 characters apart must use every group
/// in the run. A padded card stands alone between labels, but a padded table
/// row always has cells left over, so a table of numbers is never masked.
///
/// A card that crosses a line break may have a group shorter than 4 digits
/// only at its end, or at its start when that group ends its line. Cards
/// print in groups of 4, or 4-6-5 for Amex, with at most a short last group,
/// so checkout boxes and a card hard-wrapped after its first 3 digits still
/// match. A list of phone numbers one per line does not: one line's last
/// group and the next line's `415-555` would otherwise pass as a card about
/// half the time.
enum CardNumberFinder {
    /// More separator characters than this between two groups is a wide gap.
    private static let narrowGapLimit = 3

    /// One run of digits inside the candidate.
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
                // A phone number just before a card can join the card's first
                // groups and pass Luhn by chance. Widen to any card that starts
                // inside the stretch and reaches further, so no card digits stay.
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

    /// The last group of the longest valid card that starts at `start`.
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
            if SecretChecks.isCardNumber(digits: digits)
                && (!crossesWideGap || coversWholeRun)
                && hasCardGroups
            {
                best = end
            }
        }
        return best
    }

    /// The last group a padded card must reach to use its whole run.
    ///
    /// A 1 or 2 digit last group is optional, so a padded card followed by a
    /// close month or count, as in `4242      ...      4242 12/28`, still
    /// counts as using its whole run.
    private static func lastNeededGroup(in groups: [DigitGroup]) -> Int {
        let hasShortLastGroup = groups.count > 1 && groups[groups.count - 1].digits.count < 3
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
