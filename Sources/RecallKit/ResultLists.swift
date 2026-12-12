struct ResultLists {
    private var lists: [[String]] = []
    private var items: [String: SearchItem] = [:]

    mutating func add(_ results: [(SearchItem.Source, String)], foundBy mode: SearchMode) {
        var keys: [String] = []
        for (source, snippet) in results {
            let key = Self.key(for: source)
            keys.append(key)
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
        lists.append(keys)
    }

    func fused(limit: Int) -> [SearchItem] {
        let ranked = RankFusion.fuse(lists).compactMap { entry -> SearchItem? in
            guard var item = items[entry.key] else { return nil }
            item.score = entry.score
            return item
        }
        return Array(Diversify.apply(ranked).prefix(limit))
    }

    private static func key(for source: SearchItem.Source) -> String {
        switch source {
        case .screen(let moment): "screen:\(moment.id.uuidString)"
        case .audio(let record): "audio:\(record.id ?? -1)"
        }
    }
}
