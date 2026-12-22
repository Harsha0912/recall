struct ResultLists {
    enum Rank: Int {
        case first, next, other
    }

    private var lists: [[String]] = []
    private var items: [String: SearchItem] = [:]
    private var weakMatches: Set<String> = []
    private var ranks: [String: Rank] = [:]
    private var snippets: [String: @Sendable () -> String] = [:]

    var hasKeywordMatches: Bool { keywordMatches > 0 }
    var keywordMatches: Int { ranks.values.count { $0 != .other } }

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

    mutating func add(
        _ results: [(SearchItem.Source, String)],
        foundBy mode: SearchMode,
        query: String = "",
        rank: Rank? = nil
    ) {
        let rank = rank ?? (mode == .keyword ? .first : .other)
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
            if rank.rawValue < (ranks[key] ?? .other).rawValue { ranks[key] = rank }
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

    func fused(limit: Int, groupingSpeech: Bool = false, query: String = "") -> [SearchItem] {
        let fused = RankFusion.fuse(lists).compactMap { entry -> SearchItem? in
            guard var item = items[entry.key] else { return nil }
            item.score = entry.score
            item.belowFloor =
                weakMatches.contains(entry.key) && !item.foundBy.contains(.keyword)
            return item
        }
        let ranked = [Rank.first, .next, .other].flatMap { rank in
            fused.filter { (ranks[Self.key(for: $0.source)] ?? .other) == rank }
        }
        let distinct = Diversify.apply(ranked)
        let grouped = groupingSpeech ? Diversify.groupSpeech(distinct) : distinct
        return Diversify.repeatsLast(grouped, query: query, limit: limit).map { item in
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
