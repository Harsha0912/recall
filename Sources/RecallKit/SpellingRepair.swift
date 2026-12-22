import Foundation
import RecallEmbeddings
import RecallStorage

struct Respelling: Equatable, Sendable {
    let query: String
    let typed: [String]
    let used: [String]
    let foundTyped: Bool

    var note: String {
        let quoted = { (words: [String]) in words.map { "“\($0)”" }.joined(separator: ", ") }
        return foundTyped
            ? "Also showing \(quoted(used))."
            : "No \(quoted(typed)) found. Showing \(quoted(used))."
    }
}

struct SpellingRepair {
    static let enoughMatches = 3
    private static let lengths = 4...24
    private static let rare = 2
    private static let muchMoreCommon = 10
    private static let common = 50
    private static let mostWords = 12
    private static let mostRepairs = 3
    private static let closest = 4
    private static let realWord = 1.0
    private static let sameMoment = 4.0

    private struct Word {
        let range: Range<String.Index>
        let shown: String
        let folded: String
    }

    private struct Choice {
        let word: String
        var score: Double
    }

    let database: RecallDatabase
    let engine: any EmbeddingEngine

    func respelling(of query: String, stillTyping: Bool) async throws -> Respelling? {
        let words = Self.words(in: query)
        guard !words.isEmpty else { return nil }
        let endsInWord = stillTyping && words.last?.range.upperBound == query.endIndex
        var searches = words.map(\.folded)
        if endsInWord { searches[searches.count - 1] += "*" }
        let seen = try database.sightings(of: searches, upTo: Self.rare + 1)
        var doubtful = words.indices.filter { seen[$0] <= Self.rare }
        guard !doubtful.isEmpty,
            let real = try await engine.knownWords(doubtful.map { words[$0].folded })
        else { return nil }
        doubtful.removeAll { real.contains(words[$0].folded) }
        let beside = words.indices
            .filter { seen[$0] > Self.rare && !(endsInWord && $0 == words.count - 1) }
            .map { words[$0].folded }

        var fixed = query
        var typed: [String] = []
        var used: [String] = []
        var foundTyped = false
        for index in doubtful.prefix(Self.mostRepairs).reversed() {
            guard let better = try await fix(words[index].folded, seen: seen[index], beside: beside)
            else { continue }
            fixed.replaceSubrange(words[index].range, with: better)
            typed.insert(words[index].shown, at: 0)
            used.insert(better, at: 0)
            foundTyped = foundTyped || seen[index] > 0
        }
        guard !used.isEmpty else { return nil }
        return Respelling(query: fixed, typed: typed, used: used, foundTyped: foundTyped)
    }

    private func fix(_ word: String, seen: Int, beside: [String]) async throws -> String? {
        let fixes = Misspelling.fixes(for: word)
        let counts = try database.sightings(of: fixes.map(\.word), upTo: Self.common)
        let needed = max(1, seen * Self.muchMoreCommon)
        var choices = zip(fixes, counts).compactMap { fix, count -> Choice? in
            guard count >= needed else { return nil }
            return Choice(word: fix.word, score: log1p(Double(count)) - fix.cost)
        }
        guard !choices.isEmpty else { return try split(word, needed: needed) }
        guard choices.count > 1 else { return choices[0].word }
        let real = try await engine.knownWords(choices.map(\.word)) ?? []
        for index in choices.indices where real.contains(choices[index].word) {
            choices[index].score += Self.realWord
        }
        choices.sort { ($1.score, $0.word) < ($0.score, $1.word) }
        guard !beside.isEmpty else { return choices[0].word }
        choices = Array(choices.prefix(Self.closest))
        let company = beside.joined(separator: " ")
        let together = try database.sightings(of: choices.map { "\($0.word) \(company)" }, upTo: 1)
        for index in choices.indices where together[index] > 0 {
            choices[index].score += Self.sameMoment
        }
        return choices.min { ($1.score, $0.word) < ($0.score, $1.word) }?.word
    }

    private func split(_ word: String, needed: Int) throws -> String? {
        let splits = Misspelling.splits(of: word)
        let counts = try database.sightings(of: splits, upTo: Self.common)
        guard let most = counts.max(), most >= needed, let index = counts.firstIndex(of: most)
        else { return nil }
        return splits[index].replacingOccurrences(of: "-", with: " ")
    }

    private static func words(in query: String) -> [Word] {
        query.split(whereSeparator: \.isWhitespace).compactMap { chunk -> Word? in
            guard let start = chunk.firstIndex(where: \.isLetter),
                let end = chunk.lastIndex(where: \.isLetter)
            else { return nil }
            let core = chunk[start...end]
            guard core.count == chunk.filter({ $0.isLetter || $0.isNumber }).count else {
                return nil
            }
            let folded = core.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: nil
            )
            guard lengths.contains(folded.utf8.count),
                folded.utf8.allSatisfy({ (97...122).contains($0) }),
                !WordShare.fillers.contains(folded)
            else { return nil }
            return Word(range: core.startIndex..<core.endIndex, shown: String(core), folded: folded)
        }
        .prefix(mostWords)
        .map { $0 }
    }
}
