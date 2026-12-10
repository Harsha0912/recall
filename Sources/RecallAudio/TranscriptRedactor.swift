import Foundation
import RecallCore

public struct TranscriptRedactor: Sendable {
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

    private static func digit(for word: String) -> Character? {
        let letters = word.lowercased().filter(\.isLetter)
        return digitWords[letters]
    }
}
