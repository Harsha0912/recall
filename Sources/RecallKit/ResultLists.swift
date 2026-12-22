import Foundation

struct ResultLists {
    private var lists: [[String]] = []
    private var items: [String: SearchItem] = [:]
    private var weakMatches: Set<String> = []
    private var unranked: [String] = []
    private var snippets: [String: @Sendable () -> String] = [:]

    var hasKeywordMatches: Bool { items.values.contains { $0.foundBy.contains(.keyword) } }

    var sources: [SearchItem.Source] { items.values.map(\.source) }

    mutating func markWeak(_ source: SearchItem.Source) {
        weakMatches.insert(Self.key(for: source))
    }

    mutating func describe(
        _ source: SearchItem.Source,
        with snippet: @escaping @Sendable () -> String
    ) {
        snippets[Self.key(for: source)] = snippet
    }

    func onlyWeakMatches(_ page: [SearchItem]) -> Bool {
        !page.isEmpty
            && page.allSatisfy {
                !$0.foundBy.contains(.keyword) && weakMatches.contains(Self.key(for: $0.source))
            }
    }

    mutating func addUnranked(_ results: [(SearchItem.Source, String)]) {
        for (source, snippet) in results {
            let key = Self.key(for: source)
            if items[key] == nil { unranked.append(key) }
            items[key] =
                items[key]
                ?? SearchItem(
                    source: source,
                    snippet: snippet,
                    score: 0,
                    foundBy: [.keyword]
                )
        }
    }

    mutating func add(
        _ results: [(SearchItem.Source, String)],
        foundBy mode: SearchMode,
        query: String = ""
    ) {
        let phrase = mode == .keyword && results.count > 1 ? AdjacentWords(query) : nil
        var adjacent: [String] = []
        var keys: [String] = []
        for (source, snippet) in results {
            let key = Self.key(for: source)
            if phrase?.matches(snippet) == true {
                adjacent.append(key)
            } else {
                keys.append(key)
            }
            if var existing = items[key] {
                existing.foundBy.insert(mode)
                if mode == .keyword {
                    existing.snippet = snippet
                }
                items[key] = existing
            } else {
                items[key] = SearchItem(source: source, snippet: snippet, score: 0, foundBy: [mode])
            }
        }
        lists.append(adjacent.isEmpty ? keys : adjacent + keys)
    }

    func fused(
        limit: Int,
        groupingSpeech: Bool = false,
        query: String = "",
        newerFirst strength: Double = 0,
        lastWordUnfinished: Bool = false,
        realMatchesFirst: Bool = false,
        now: Date = Date()
    ) -> [SearchItem] {
        let scores = RankFusion.fuse(lists)
        let known = Set(scores.map(\.key))
        let rest = unranked.filter { !known.contains($0) }.map { (key: $0, score: 0.0) }
        let fused = (scores + rest).compactMap { entry -> SearchItem? in
            guard var item = items[entry.key] else { return nil }
            item.score = entry.score
            item.belowFloor =
                weakMatches.contains(entry.key) && !item.foundBy.contains(.keyword)
            return item
        }
        let hasEveryWord = { (item: SearchItem) in item.foundBy.contains(.keyword) }
        let matches = fused.filter(hasEveryWord)
        let newer = NewerFirst(
            query: query,
            matches: matches.count,
            strength: strength,
            now: now,
            lists: matches.contains { $0.foundBy.contains(.meaning) } ? 2 : 1,
            lastWordUnfinished: lastWordUnfinished,
            wholeWordsFirst: realMatchesFirst
        )
        let ranked = newer.ordered(matches) + fused.filter { !hasEveryWord($0) }
        let distinct = Diversify.apply(ranked)
        let grouped = groupingSpeech ? Diversify.groupSpeech(distinct) : distinct
        return Diversify.repeatsLast(
            grouped,
            query: query,
            limit: limit,
            nearCopies: strength > 0,
            joiningSimilar: realMatchesFirst
        ).map { item in
            guard item.snippet.isEmpty, let snippet = snippets[Self.key(for: item.source)] else {
                return item
            }
            var item = item
            item.snippet = snippet()
            return item
        }
    }

    private static func key(for source: SearchItem.Source) -> String {
        switch source {
        case .screen(let moment): "screen:\(moment.id.uuidString)"
        case .audio(let record): "audio:\(record.id ?? -1)"
        }
    }
}
