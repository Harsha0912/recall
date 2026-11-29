/// Collects the ranked lists of one search and fuses them.
///
/// The same moment can come back from keyword and from meaning search. A
/// key per row ("screen" plus the moment ID, or "audio" plus the segment ID)
/// lets `RankFusion` see that it is one item found twice.
struct ResultLists {
    private var lists: [[String]] = []
    private var items: [String: SearchItem] = [:]

    /// Adds one ranked list, best first.
    mutating func add(_ results: [(SearchItem.Source, String)], foundBy mode: SearchMode) {
        var keys: [String] = []
        for (source, snippet) in results {
            let key = Self.key(for: source)
            keys.append(key)
            if var existing = items[key] {
                existing.foundBy.insert(mode)
                // Keep the keyword snippet: it shows the matching words.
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

    /// Every item once, best first, at most `limit`.
    func fused(limit: Int) -> [SearchItem] {
        RankFusion.fuse(lists).prefix(limit).compactMap { entry in
            guard var item = items[entry.key] else { return nil }
            item.score = entry.score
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
