import Foundation
import RecallCore

public struct TranscriptRedactor: Sendable {
    static let minimumSpokenDigits = 13
    static let carriedSeconds: TimeInterval = 10
    static let carriedWords = 8

    public struct Spoken: Equatable, Sendable {
        public let text: String
        public let endedAt: Date

        public init(redactedText: String, endedAt: Date) {
            self.text = String(TranscriptRedactor.lastWords(of: redactedText).suffix(256))
            self.endedAt = endedAt
        }
    }

    private let redactor: Redactor

    public init(redactor: Redactor = Redactor()) {
        self.redactor = redactor
    }

    public func redact(_ text: String) -> String {
        redactor.redact(maskSpokenCardNumbers(in: text))
    }

    public func redact(_ text: String, startingAt start: Date, after previous: Spoken?) -> String {
        let alone = redact(text)
        guard let previous, abs(start.timeIntervalSince(previous.endedAt)) <= Self.carriedSeconds
        else { return alone }
        let cue = previous.text
        let maskedCue = redact(cue)
        let together = redact(cue + " " + alone)
        guard !cue.isEmpty, together.hasPrefix(maskedCue + " ") else { return alone }
        return redact(String(together.dropFirst(maskedCue.count + 1)))
    }

    func maskingCue(from discarded: Spoken?) -> Spoken? {
        guard let discarded else { return nil }
        let cue: String
        switch redact("1234 sample", startingAt: discarded.endedAt, after: discarded) {
        case RedactionRule.passwordAssignment.mask: cue = "password:"
        case RedactionRule.passwordSentence.mask + " sample": cue = "password is"
        case RedactionRule.pinSentence.mask + " sample": cue = "pin is"
        case RedactionRule.cardNumberSentence.mask + " sample": cue = "card number is"
        default: return nil
        }
        return Spoken(redactedText: cue, endedAt: discarded.endedAt)
    }

    private static func lastWords(of text: String) -> String {
        var cue = text.split(whereSeparator: \.isWhitespace).suffix(carriedWords)
            .joined(separator: " ")
        while let last = cue.last, ".,!?\u{2026}".contains(last) {
            cue.removeLast()
        }
        return cue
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
