import Foundation

public enum RecallCue {
    public static let maximumPromptLength = 1_000
    public static let maximumTerms = 6
    public static let minimumTermLength = 3
    public static let minimumQuoteWords = 3
    public static let maximumQuoteLength = 80

    public static let recallPhrases: [[String]] = [
        ["yesterday"],
        ["last", "week"],
        ["earlier", "today"],
        ["i", "saw"],
        ["i", "was", "reading"],
        ["i", "was", "looking", "at"],
        ["i", "was", "watching"],
    ]

    static let conversationPhrases: [[String]] = [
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

    static let requestVerbs: Set<String> = [
        "bring", "check", "dig", "fetch", "find", "get", "give", "grab", "help", "list", "look",
        "open", "please", "pull", "recall", "remember", "search", "see", "show", "tell",
    ]

    static let fillerWords: Set<String> = [
        "again", "ago", "all", "also", "any", "back", "been", "being", "bit", "bring", "check",
        "could", "day", "did", "dig", "doing", "done", "earlier", "fetch", "find", "get", "give",
        "got", "grab", "had", "has", "have", "help", "hour", "hours", "into", "just", "know",
        "last", "list", "look", "looking", "minutes", "morning", "not", "now", "one", "ones",
        "open", "out", "please", "pull", "read", "reading", "really", "recall", "remember",
        "saw", "search", "see", "seen", "should", "show", "some", "something", "still", "stuff",
        "tell", "than", "then", "there", "these", "they", "thing", "things", "those", "time",
        "today", "very", "watching", "week", "were", "will", "work", "working", "would",
        "yesterday",
    ]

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
        if !text.contains(where: { codeMarks.contains($0) }) {
            let quoted = quotedPhrases(in: text)
                .filter(isSearchPhrase)
                .flatMap { words(in: $0) }
                .filter(isQuotedTerm)
            if !quoted.isEmpty {
                return Array(unique(quoted).prefix(maximumTerms))
            }
        }
        return cuedTerms(in: words(in: text))
    }

    static func quotedPhrases(in text: String) -> [String] {
        let characters = Array(text)
        var phrases: [String] = []
        var index = 0
        while index < characters.count {
            let quote = characters[index]
            guard let close = closingQuotes[quote], opens(at: index, in: characters),
                let end = closing(close, from: index, in: characters)
            else {
                index += 1
                continue
            }
            phrases.append(String(characters[(index + 1)..<end]))
            index = end + 1
        }
        return phrases
    }

    static func words(in text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }

    private static func cuedTerms(in words: [String]) -> [String]? {
        guard recallPhrases.contains(where: { appears($0, in: words) }),
            !conversationPhrases.contains(where: { appears($0, in: words) }),
            !talksAboutTheAssistant(words)
        else {
            return nil
        }
        let cueWords = Set(recallPhrases.joined())
        let content = unique(words.filter { isContent($0) && !cueWords.contains($0) })
        guard !content.isEmpty, content.count <= maximumTerms else { return nil }
        return content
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
        isQuotedTerm(word) && !fillerWords.contains(word)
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
