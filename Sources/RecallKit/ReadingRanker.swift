import Foundation

public struct ReadingCluster: Equatable, Sendable {
    public let label: String
    public let queries: [String]
    public let count: Int
    public let lastSearched: Date
    public let score: Double
}

public enum ReadingRanker {
    public static let similarityThreshold = 0.5
    public static let halfLifeDays = 3.0
    public static let secondsPerDay = 86_400.0
    public static let minimumTokenLength = 2
    public static let minimumStemLength = 3
    public static let defaultLimit = 10
    public static let stopwords: Set<String> = [
        "a", "about", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does", "for",
        "from", "how", "i", "if", "in", "is", "it", "me", "my", "of", "on", "or", "that", "the",
        "this", "to", "vs", "was", "what", "when", "where", "which", "who", "why", "with", "you",
        "your",
    ]

    private static let sibilantEndings = ["ss", "x", "z", "ch", "sh"]
    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
    private static let undoubleExceptions: Set<Character> = [
        "a", "e", "i", "o", "u", "l", "s", "z",
    ]

    public static func rank(
        _ searches: [(query: String, date: Date)],
        now: Date,
        limit: Int = defaultLimit
    ) -> [ReadingCluster] {
        var entries: [Entry] = []
        var position: [String: Int] = [:]
        for search in searches {
            if let index = position[search.query] {
                entries[index].add(search.date, now: now)
                continue
            }
            let queryTokens = tokens(in: search.query)
            guard !queryTokens.isEmpty else { continue }
            position[search.query] = entries.count
            var entry = Entry(query: search.query, tokens: queryTokens)
            entry.add(search.date, now: now)
            entries.append(entry)
        }
        var parent = Array(entries.indices)
        for first in entries.indices {
            for second in (first + 1)..<entries.count {
                let similarity = jaccard(entries[first].tokens, entries[second].tokens)
                if similarity >= similarityThreshold {
                    join(first, second, in: &parent)
                }
            }
        }
        var groups: [Int: [Entry]] = [:]
        for index in entries.indices {
            let top = root(of: index, in: &parent)
            groups[top, default: []].append(entries[index])
        }
        let clusters = groups.values.map(cluster)
        return Array(clusters.sorted(by: ranksBefore).prefix(max(0, limit)))
    }

    public static func tokens(in query: String) -> Set<String> {
        let words = query.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) })
        var found: Set<String> = []
        for word in words {
            let token = String(word)
            guard token.count >= minimumTokenLength, !stopwords.contains(token) else { continue }
            found.insert(stem(token))
        }
        return found
    }

    public static func stem(_ token: String) -> String {
        if let base = strip("ing", from: token) ?? strip("ed", from: token),
            base.contains(where: { vowels.contains($0) })
        {
            return undoubled(base)
        }
        if let base = strip("es", from: token),
            sibilantEndings.contains(where: { base.hasSuffix($0) })
        {
            return base
        }
        if !token.hasSuffix("ss"), let base = strip("s", from: token) {
            return base
        }
        return token
    }

    public static func weight(of date: Date, now: Date) -> Double {
        let ageDays = max(0, now.timeIntervalSince(date)) / secondsPerDay
        return pow(0.5, ageDays / halfLifeDays)
    }

    private struct Entry {
        let query: String
        let tokens: Set<String>
        var count = 0
        var last = Date.distantPast
        var score = 0.0

        mutating func add(_ date: Date, now: Date) {
            count += 1
            last = max(last, date)
            score += ReadingRanker.weight(of: date, now: now)
        }
    }

    private static func strip(_ suffix: String, from token: String) -> String? {
        guard token.hasSuffix(suffix), token.count - suffix.count >= minimumStemLength else {
            return nil
        }
        return String(token.dropLast(suffix.count))
    }

    private static func undoubled(_ base: String) -> String {
        let letters = Array(base)
        guard letters.count > minimumStemLength, let last = letters.last else { return base }
        guard letters[letters.count - 2] == last, !undoubleExceptions.contains(last) else {
            return base
        }
        return String(letters.dropLast())
    }

    private static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        let shared = lhs.intersection(rhs).count
        let all = lhs.union(rhs).count
        return all == 0 ? 0 : Double(shared) / Double(all)
    }

    private static func root(of index: Int, in parent: inout [Int]) -> Int {
        var top = index
        while parent[top] != top {
            top = parent[top]
        }
        var current = index
        while parent[current] != top {
            let next = parent[current]
            parent[current] = top
            current = next
        }
        return top
    }

    private static func join(_ first: Int, _ second: Int, in parent: inout [Int]) {
        let lhs = root(of: first, in: &parent)
        let rhs = root(of: second, in: &parent)
        if lhs != rhs {
            parent[max(lhs, rhs)] = min(lhs, rhs)
        }
    }

    private static func cluster(_ members: [Entry]) -> ReadingCluster {
        let newest = members.sorted { lhs, rhs in
            lhs.last != rhs.last ? lhs.last > rhs.last : lhs.query < rhs.query
        }
        let topCount = newest.map(\.count).max() ?? 0
        let label = newest.first(where: { $0.count == topCount })?.query ?? ""
        return ReadingCluster(
            label: label,
            queries: newest.map(\.query),
            count: members.reduce(0) { $0 + $1.count },
            lastSearched: newest.first?.last ?? .distantPast,
            score: members.reduce(0.0) { $0 + $1.score }
        )
    }

    private static func ranksBefore(_ lhs: ReadingCluster, _ rhs: ReadingCluster) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        if lhs.lastSearched != rhs.lastSearched {
            return lhs.lastSearched > rhs.lastSearched
        }
        return lhs.label < rhs.label
    }
}
