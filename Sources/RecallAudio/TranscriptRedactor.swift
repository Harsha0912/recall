import Foundation
import RecallCore

public struct TranscriptRedactor: Sendable {
    static let minimumSpokenDigits = 13
    static let carriedSeconds: TimeInterval = 10
    static let carriedWords = 8
    static let closeSeconds: TimeInterval = 0.5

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

    func maskingCue(from line: SpokenLine) -> SpokenLine? {
        maskingCue(from: line.words).map {
            SpokenLine(stream: line.stream, startedAt: line.startedAt, words: $0)
        }
    }

    func carriesOn(_ line: String, in hidden: String) -> Bool {
        var kept = hidden.split(whereSeparator: \.isWhitespace)
        return line.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            if let index = kept.firstIndex(of: word) {
                kept.remove(at: index)
                return true
            }
            return !Self.belongsToACue(word)
        }
    }

    private static let cueParts = ["pass", "pwd", "key", "token", "secret", "mysql"]
    private static let cueWords: Set<String> = [
        "pin", "pincode", "pinnumber", "card", "cardnumber", "number", "code", "security",
        "securitycode", "cvv", "cvv2", "cvc", "cvc2", "csc", "csc2", "is", "was", "bearer",
        "basic", "authorization", "curl", "private",
    ]

    private static func belongsToACue(_ word: Substring) -> Bool {
        let scalars = word.lowercased().unicodeScalars
        let joined = scalars.filter { $0.properties.generalCategory != .format }
        let apart = scalars.map { $0.properties.generalCategory == .format ? " " : $0 }
        return [String.UnicodeScalarView(joined), String.UnicodeScalarView(apart)].contains {
            let plain = String($0)
            return plain.hasPrefix("-")
                || plain.contains { ":=\u{FF1A}\u{FF1D}".contains($0) }
                || cueParts.contains(where: plain.contains)
                || plain.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.contains {
                    cueWords.contains(String($0))
                }
        }
    }

    func followsClosely(_ start: Date, after previous: Spoken?) -> Bool {
        guard let previous else { return false }
        return start.timeIntervalSince(previous.endedAt) <= Self.closeSeconds
    }

    func maskOpening(of text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return text }
        var digits = 0
        var length = 0
        for word in words {
            let count = Self.digitCount(in: word)
            guard count > 0 else { break }
            digits += count
            length += 1
        }
        if digits < 3 { length = Self.mixesLettersAndDigits(first) ? 1 : 0 }
        guard length > 0 else { return text }
        return ([RedactionRule.passwordSentence.mask] + words.dropFirst(length))
            .joined(separator: " ")
    }

    private static let edges = CharacterSet(charactersIn: ",.?!'\u{2019}:;\"\u{2026}")
    private static let digitUnits: Set<String> = [
        "st", "nd", "rd", "th", "am", "pm", "k", "s", "d", "gb", "mb",
    ]

    private static func digitCount(in word: String) -> Int {
        let core = word.trimmingCharacters(in: edges)
        if core.allSatisfy({ $0.isNumber || ".,-".contains($0) }) {
            return core.filter(\.isNumber).count
        }
        return core.contains(where: \.isNumber) || digit(for: core) == nil ? 0 : 1
    }

    private static func mixesLettersAndDigits(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: edges).lowercased()
        guard core.contains(where: \.isNumber), core.contains(where: \.isLetter) else {
            return false
        }
        return !digitUnits.contains(String(core.drop { $0.isNumber || $0 == ":" }))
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
