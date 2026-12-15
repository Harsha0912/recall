import Foundation

public enum RecallCue {
    public static let maximumPromptLength = 1_000
    private static let maximumTerms = 6
    private static let minimumTermLength = 3
    private static let minimumQuoteWords = 3
    private static let maximumQuoteLength = 80

    private static let seeingPhrases: [[String]] = [
        ["i", "saw"],
        ["did", "i", "see"],
        ["i", "was", "reading"],
        ["i", "was", "looking", "at"],
        ["i", "was", "watching"],
    ]

    private static let timePhrases: [[String]] = [
        ["yesterday"],
        ["last", "week"],
        ["earlier", "today"],
    ]

    private static let requestPhrases: [[String]] = [
        ["find"],
        ["show", "me"],
        ["look", "up"],
        ["pull", "up"],
        ["search", "for"],
        ["what", "was"],
        ["what", "were"],
        ["where", "was"],
        ["where", "were"],
    ]

    private static let conversationPhrases: [[String]] = [
        ["i", "said"],
        ["i", "mentioned"],
        ["i", "asked"],
        ["i", "told"],
        ["we", "discussed"],
        ["we", "talked"],
        ["this", "conversation"],
        ["this", "chat"],
        ["this", "session"],
    ]

    private static let requestVerbs: Set<String> = [
        "bring", "check", "dig", "fetch", "find", "get", "give", "grab", "help", "list", "look",
        "open", "please", "pull", "recall", "remember", "search", "see", "show", "tell",
    ]

    private static let fillerWords: Set<String> = [
        "again", "ago", "all", "also", "any", "around", "back", "been", "being", "bit", "but",
        "could", "day", "doing", "done", "got", "had", "has", "have", "here", "hour", "hours",
        "into", "just", "know", "maybe", "minutes", "morning", "not", "now", "one", "ones", "out",
        "read", "really", "seen", "should", "some", "something", "still", "stuff", "than",
        "then", "there", "these", "they", "thing", "things", "those", "time", "very", "will",
        "work", "working", "would",
    ]

    private static let cueWords: Set<String> = Set(
        (seeingPhrases + timePhrases + requestPhrases).joined()
    ).union(requestVerbs)

    private static let closingQuotes: [Character: Character] = [
        "\"": "\"",
        "'": "'",
        "\u{201C}": "\u{201D}",
        "\u{2018}": "\u{2019}",
    ]
    private static let afterQuote: Set<Character> = [".", ",", "?", "!"]
    private static let codeMarks: Set<Character> = ["{", "}", ";", "=", "`"]
    private static let codeInQuote = #"[(){}\[\]<>=;\\_$|`]|\w[./]\w"#

    public static func terms(in prompt: String) -> [String]? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maximumPromptLength, !text.contains("```") else {
            return nil
        }
        let hasCode = text.contains(where: { codeMarks.contains($0) })
        let found = hasCode ? Quotes(phrases: [], rest: text) : quotes(in: text)
        let outside = words(in: found.rest)
        guard !conversationPhrases.contains(where: { appears($0, in: outside) }),
            !talksAboutTheAssistant(outside)
        else {
            return nil
        }
        let signals = [seeingPhrases, timePhrases, requestPhrases].filter { phrases in
            phrases.contains { appears($0, in: outside) }
        }.count
        let quoted = found.phrases
            .filter(isSearchPhrase)
            .flatMap { words(in: $0) }
            .filter(isQuotedTerm)
        if signals >= 1, !quoted.isEmpty {
            return Array(unique(quoted).prefix(maximumTerms))
        }
        guard signals >= 2 else { return nil }
        let content = unique(words(in: text).filter(isContent))
        guard !content.isEmpty, content.count <= maximumTerms else { return nil }
        return content
    }

    private struct Quotes {
        var phrases: [String]
        var rest: String
    }

    private static func quotes(in text: String) -> Quotes {
        let characters = Array(text)
        var found = Quotes(phrases: [], rest: "")
        var index = 0
        while index < characters.count {
            let quote = characters[index]
            guard let close = closingQuotes[quote], opens(at: index, in: characters),
                let end = closing(close, from: index, in: characters)
            else {
                found.rest.append(quote)
                index += 1
                continue
            }
            found.phrases.append(String(characters[(index + 1)..<end]))
            found.rest.append(" ")
            index = end + 1
        }
        return found
    }

    private static func words(in text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }

    private static func talksAboutTheAssistant(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard words[index] == "you", index + 1 < words.count else { return false }
            return !requestVerbs.contains(words[index + 1])
        }
    }

    private static func opens(at index: Int, in characters: [Character]) -> Bool {
        index == 0 || characters[index - 1].isWhitespace
    }

    private static func closing(_ close: Character, from start: Int, in text: [Character]) -> Int? {
        var index = start + 1
        while index < text.count, !text[index].isNewline {
            let next = index + 1 < text.count ? text[index + 1] : nil
            let endsHere = next.map { $0.isWhitespace || afterQuote.contains($0) } ?? true
            if text[index] == close, index > start + 1, endsHere {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func isSearchPhrase(_ phrase: String) -> Bool {
        phrase.count <= maximumQuoteLength
            && phrase.range(of: codeInQuote, options: .regularExpression) == nil
            && words(in: phrase).count >= minimumQuoteWords
    }

    private static func isQuotedTerm(_ word: String) -> Bool {
        word.count >= minimumTermLength && !ReadingRanker.stopwords.contains(word)
    }

    private static func isContent(_ word: String) -> Bool {
        isQuotedTerm(word) && !fillerWords.contains(word) && !cueWords.contains(word)
    }

    private static func appears(_ phrase: [String], in words: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        return (0...(words.count - phrase.count)).contains { start in
            words[start..<(start + phrase.count)].elementsEqual(phrase)
        }
    }

    private static func unique(_ words: [String]) -> [String] {
        var seen: Set<String> = []
        return words.filter { seen.insert($0).inserted }
    }
}
