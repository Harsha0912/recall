import Foundation
import RecallCore

/// Masks secrets in transcript text before it is saved.
///
/// It runs the same `Redactor` as screen text, so "4242 4242 4242 4242" and
/// "my password is hunter2" are masked when the engine writes them that way.
/// Speech adds one case screen text does not have: a card number read out
/// digit by digit as words ("four two four two ..."). Runs of 13 or more
/// spoken digits are turned into numerals and checked with the same card
/// rule; a run that is a valid card is masked.
///
/// Not covered: numbers said in pairs or groups ("forty two forty two"),
/// passwords spelled letter by letter, and anything the engine mishears.
public struct TranscriptRedactor: Sendable {
    /// A card number has at least 13 digits.
    static let minimumSpokenDigits = 13

    private let redactor: Redactor

    public init(redactor: Redactor = Redactor()) {
        self.redactor = redactor
    }

    public func redact(_ text: String) -> String {
        redactor.redact(maskSpokenCardNumbers(in: text))
    }

    private static let digitWords: [String: Character] = [
        "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4",
        "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
    ]

    /// Replaces each run of spoken digits that forms a card with a mask.
    private func maskSpokenCardNumbers(in text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var output: [String] = []
        var run: [String] = []

        func finishRun() {
            let digits = String(run.compactMap { Self.digit(for: $0) })
            let isCard = run.count >= Self.minimumSpokenDigits && redactor.redact(digits) != digits
            output += isCard ? [RedactionRule.cardNumber.mask] : run
            run = []
        }

        for word in words {
            if Self.digit(for: word) != nil {
                run.append(word)
            } else {
                finishRun()
                output.append(word)
            }
        }
        finishRun()
        return output.joined(separator: " ")
    }

    /// The digit a spoken word stands for, ignoring case and punctuation
    /// such as the comma in "four, two".
    private static func digit(for word: String) -> Character? {
        let letters = word.lowercased().filter(\.isLetter)
        return digitWords[letters]
    }
}
