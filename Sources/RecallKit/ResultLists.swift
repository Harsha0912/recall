struct ResultLists {
    private var lists: [[String]] = []
    private var items: [String: SearchItem] = [:]
    private var weakMatches: Set<String> = []

    mutating func markWeak(_ source: SearchItem.Source) {
        weakMatches.insert(Self.key(for: source))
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

    func fused(limit: Int, groupingSpeech: Bool = false) -> [SearchItem] {
        let ranked = RankFusion.fuse(lists).compactMap { entry -> SearchItem? in
            guard var item = items[entry.key] else { return nil }
            item.score = entry.score
            item.belowFloor =
                weakMatches.contains(entry.key) && !item.foundBy.contains(.keyword)
            return item
        }
        let distinct = Diversify.apply(ranked)
        return Array(
            (groupingSpeech ? Diversify.groupSpeech(distinct) : distinct).prefix(limit)
        )
    }

    private static func key(for source: SearchItem.Source) -> String {
        switch source {
        case .screen(let moment): "screen:\(moment.id.uuidString)"
        case .audio(let record): "audio:\(record.id ?? -1)"
        }
    }
}
