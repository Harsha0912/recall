import Foundation

public struct ReadingCluster: Equatable, Sendable {
    public let label: String
    public let queries: [String]
    public let count: Int
    public let lastSearched: Date
    public let score: Double
    public let pages: [ReadingPage]
    public let dwell: TimeInterval
}

public struct ReadingVisit: Equatable, Sendable {
    public let openedAt: Date
    public var dwell: TimeInterval

    public init(openedAt: Date, dwell: TimeInterval) {
        self.openedAt = openedAt
        self.dwell = dwell
    }
}

public struct ReadingPage: Equatable, Sendable {
    public let title: String
    public let host: String
    public let visits: [ReadingVisit]
    public let url: String

    public init(title: String, host: String, visits: [ReadingVisit], url: String = "") {
        self.title = title
        self.host = host
        self.visits = visits
        self.url = url
    }
}

public enum ReadingRanker {
    public static let similarityThreshold = 0.5
    public static let halfLifeDays = 3.0
    public static let secondsPerDay = 86_400.0
    public static let minimumTokenLength = 2
    public static let minimumStemLength = 3
    public static let defaultLimit = 10
    public static let pageWindow: TimeInterval = 300
    public static let pageLimit = 3
    public static let pageDwellCap: TimeInterval = 1_800
    public static let dwellFactor = 0.5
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
        pages: [ReadingPage] = [],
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
        let pageTokens = pages.map { (page: $0, tokens: tokens(in: $0.title)) }
        let clusters = groups.values.map { cluster($0, pages: pageTokens) }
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

    public static func dwellWeight(_ dwell: TimeInterval) -> Double {
        1 + dwellFactor * log(1 + max(0, dwell) / 60)
    }

    private struct Entry {
        let query: String
        let tokens: Set<String>
        var count = 0
        var last = Date.distantPast
        var score = 0.0
        var dates: [Date] = []

        mutating func add(_ date: Date, now: Date) {
            count += 1
            dates.append(date)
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

    private static func evidence(
        tokens topic: Set<String>,
        searchedAt dates: [Date],
        in pages: [(page: ReadingPage, tokens: Set<String>)]
    ) -> [(page: ReadingPage, dwell: TimeInterval)] {
        var matching: [(page: ReadingPage, dwell: TimeInterval)] = []
        for candidate in pages where !topic.isDisjoint(with: candidate.tokens) {
            let afterSearch = candidate.page.visits.filter { visit in
                dates.contains { searched in
                    let after = visit.openedAt.timeIntervalSince(searched)
                    return after >= 0 && after <= pageWindow
                }
            }
            guard !afterSearch.isEmpty else { continue }
            let dwell = afterSearch.reduce(0.0) { $0 + max(0, $1.dwell) }
            matching.append((page: candidate.page, dwell: min(dwell, pageDwellCap)))
        }
        let longest = matching.sorted { lhs, rhs in
            lhs.dwell != rhs.dwell ? lhs.dwell > rhs.dwell : lhs.page.title < rhs.page.title
        }
        return Array(longest.prefix(pageLimit))
    }

    private static func cluster(
        _ members: [Entry],
        pages: [(page: ReadingPage, tokens: Set<String>)]
    ) -> ReadingCluster {
        let newest = members.sorted { lhs, rhs in
            lhs.last != rhs.last ? lhs.last > rhs.last : lhs.query < rhs.query
        }
        let topCount = newest.map(\.count).max() ?? 0
        let label = newest.first(where: { $0.count == topCount })?.query ?? ""
        let attached = evidence(
            tokens: members.reduce(into: Set<String>()) { $0.formUnion($1.tokens) },
            searchedAt: members.flatMap(\.dates),
            in: pages
        )
        let dwell = attached.reduce(0.0) { $0 + $1.dwell }
        return ReadingCluster(
            label: label,
            queries: newest.map(\.query),
            count: members.reduce(0) { $0 + $1.count },
            lastSearched: newest.first?.last ?? .distantPast,
            score: members.reduce(0.0) { $0 + $1.score } * dwellWeight(dwell),
            pages: attached.map { $0.page },
            dwell: dwell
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
