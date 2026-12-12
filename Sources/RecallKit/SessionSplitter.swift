import Foundation
import RecallCore

public struct WorkSession: Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let momentIDs: [UUID]
    public let name: String
}

public enum SessionSplitter {
    public static let maximumGap: TimeInterval = 600
    public static let windowLength: TimeInterval = 300
    public static let windowStep: TimeInterval = 60
    public static let splitBelow = 0.15
    public static let detourLength: TimeInterval = 180
    public static let detourSidesAtLeast = 0.5
    public static let minimumLength: TimeInterval = 180
    public static let nameTokenCount = 3
    public static let minimumTokenLength = 3
    public static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "you", "your", "this", "that", "are", "not",
    ]

    private typealias Bag = [String: Double]

    private struct Piece {
        var range: Range<Int>
        var afterGap: Bool
    }

    public static func split(_ moments: [Moment]) -> [WorkSession] {
        let sorted = moments.sorted { $0.timestamp < $1.timestamp }
        let counts = sorted.map(features(of:))
        let idf = inverseFrequencies(counts)
        let bags = counts.map { weighted($0, idf) }
        var pieces: [Piece] = []
        for range in gapRanges(sorted) {
            var lower = range.lowerBound
            for cut in topicCuts(range, sorted, bags) + [range.upperBound] {
                let afterGap = lower == range.lowerBound && !pieces.isEmpty
                pieces.append(Piece(range: lower..<cut, afterGap: afterGap))
                lower = cut
            }
        }
        return mergeShort(pieces, sorted, bags).map { piece in
            WorkSession(
                start: sorted[piece.range.lowerBound].timestamp,
                end: finish(of: piece.range, sorted),
                momentIDs: piece.range.map { sorted[$0].id },
                name: name(of: piece.range, sorted, idf)
            )
        }
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= minimumTokenLength && !stopWords.contains($0) }
    }

    private static func titleTokens(_ moment: Moment) -> [String] {
        let title = moment.windowTitle
        let suffix = title.range(of: " - \(moment.appName)", options: .backwards)
        let appWords = Set(tokens(moment.appName))
        return tokens(String(title[..<(suffix?.lowerBound ?? title.endIndex)]))
            .filter { !appWords.contains($0) }
    }

    private static func features(of moment: Moment) -> Bag {
        var bag: Bag = ["app:\(moment.appName.lowercased())": 1]
        if let host = moment.url.flatMap({ URLComponents(string: $0)?.host }), !host.isEmpty {
            bag["host:\(host.lowercased())", default: 0] += 1
        }
        for token in titleTokens(moment) {
            bag[titleKey(token), default: 0] += 1
        }
        return bag
    }

    private static func titleKey(_ token: String) -> String {
        "title:\(token)"
    }

    private static func inverseFrequencies(_ counts: [Bag]) -> Bag {
        var documents: Bag = [:]
        for bag in counts {
            for key in bag.keys {
                documents[key, default: 0] += 1
            }
        }
        let documentCount = Double(counts.count)
        return documents.mapValues { log(1 + documentCount / $0) }
    }

    private static func weighted(_ counts: Bag, _ idf: Bag) -> Bag {
        var bag: Bag = [:]
        for (key, count) in counts {
            bag[key] = count * (idf[key] ?? 0)
        }
        return bag
    }

    private static func finish(of range: Range<Int>, _ moments: [Moment]) -> Date {
        range.reduce(moments[range.lowerBound].timestamp) { latest, index in
            max(latest, end(of: moments[index]))
        }
    }

    private static func end(of moment: Moment) -> Date {
        max(moment.timestamp, moment.updatedAt ?? moment.timestamp)
    }

    private static func length(of range: Range<Int>, _ moments: [Moment]) -> TimeInterval {
        finish(of: range, moments).timeIntervalSince(moments[range.lowerBound].timestamp)
    }

    private static func gapRanges(_ moments: [Moment]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        var latest = Date.distantPast
        for (index, moment) in moments.enumerated() {
            if index > start, moment.timestamp.timeIntervalSince(latest) > maximumGap {
                ranges.append(start..<index)
                start = index
            }
            latest = max(latest, end(of: moment))
        }
        if start < moments.count {
            ranges.append(start..<moments.count)
        }
        return ranges
    }

    private static func topicCuts(
        _ range: Range<Int>,
        _ moments: [Moment],
        _ bags: [Bag]
    ) -> [Int] {
        guard let first = range.first, let last = range.last else {
            return []
        }
        var cuts: [Int] = []
        var lowest: (cut: Int, score: Double)?
        var step = moments[first].timestamp.addingTimeInterval(windowStep)
        while step <= moments[last].timestamp {
            let score = similarity(around: step, range, moments, bags) ?? 1
            if score < splitBelow, let cut = range.first(where: { moments[$0].timestamp >= step }) {
                if score < (lowest?.score ?? .infinity) {
                    lowest = (cut: cut, score: score)
                }
            } else if let found = lowest {
                append(found.cut, to: &cuts, after: first)
                lowest = nil
            }
            step = step.addingTimeInterval(windowStep)
        }
        if let found = lowest {
            append(found.cut, to: &cuts, after: first)
        }
        return cuts
    }

    private static func append(_ cut: Int, to cuts: inout [Int], after first: Int) {
        if cut > (cuts.last ?? first) {
            cuts.append(cut)
        }
    }

    private static func similarity(
        around step: Date,
        _ range: Range<Int>,
        _ moments: [Moment],
        _ bags: [Bag]
    ) -> Double? {
        let opens = step.addingTimeInterval(-windowLength)
        let closes = step.addingTimeInterval(windowLength)
        let before = range.filter { moments[$0].timestamp >= opens && moments[$0].timestamp < step }
        let after = range.filter { moments[$0].timestamp >= step && moments[$0].timestamp < closes }
        return cosine(total(before, bags), total(after, bags))
    }

    private static func total(_ indices: some Sequence<Int>, _ bags: [Bag]) -> Bag {
        var bag: Bag = [:]
        for index in indices {
            bag.merge(bags[index], uniquingKeysWith: +)
        }
        return bag
    }

    private static func cosine(_ left: Bag, _ right: Bag) -> Double? {
        let norms = norm(left) * norm(right)
        guard norms > 0 else {
            return nil
        }
        var dot = 0.0
        for (key, value) in left {
            dot += value * (right[key] ?? 0)
        }
        return dot / norms
    }

    private static func norm(_ bag: Bag) -> Double {
        bag.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
    }

    private static func neighbours(of index: Int, in pieces: [Piece]) -> [Int] {
        var found: [Int] = []
        if index > 0, !pieces[index].afterGap {
            found.append(index - 1)
        }
        if index + 1 < pieces.count, !pieces[index + 1].afterGap {
            found.append(index + 1)
        }
        return found
    }

    private static func shortestMergeable(_ pieces: [Piece], _ moments: [Moment]) -> Int? {
        var best: (index: Int, length: TimeInterval)?
        for index in pieces.indices where !neighbours(of: index, in: pieces).isEmpty {
            let span = length(of: pieces[index].range, moments)
            if span < minimumLength, span < (best?.length ?? .infinity) {
                best = (index: index, length: span)
            }
        }
        return best?.index
    }

    private static func mergeShort(
        _ pieces: [Piece],
        _ moments: [Moment],
        _ bags: [Bag]
    ) -> [Piece] {
        var result = pieces
        while let index = shortestMergeable(result, moments) {
            if isDetour(index, in: result, moments, bags) {
                join(&result, index - 1, index + 1)
                continue
            }
            let sides = neighbours(of: index, in: result)
            let piece = total(result[index].range, bags)
            var target = sides[0]
            var targetScore = -1.0
            for side in sides {
                let score = cosine(piece, total(result[side].range, bags)) ?? -1
                if score > targetScore {
                    target = side
                    targetScore = score
                }
            }
            join(&result, min(index, target), max(index, target))
        }
        return result
    }

    private static func isDetour(
        _ index: Int,
        in pieces: [Piece],
        _ moments: [Moment],
        _ bags: [Bag]
    ) -> Bool {
        let sides = neighbours(of: index, in: pieces)
        guard sides.count == 2, length(of: pieces[index].range, moments) < detourLength else {
            return false
        }
        let before = total(pieces[sides[0]].range, bags)
        let after = total(pieces[sides[1]].range, bags)
        return (cosine(before, after) ?? 0) >= detourSidesAtLeast
    }

    private static func join(_ pieces: inout [Piece], _ low: Int, _ high: Int) {
        pieces[low].range = pieces[low].range.lowerBound..<pieces[high].range.upperBound
        pieces.removeSubrange((low + 1)...high)
    }

    private static func name(
        of range: Range<Int>,
        _ moments: [Moment],
        _ idf: Bag
    ) -> String {
        var scores: Bag = [:]
        for index in range {
            for token in titleTokens(moments[index]) {
                scores[token, default: 0] += idf[titleKey(token)] ?? 0
            }
        }
        let ranked = scores.sorted { left, right in
            left.value == right.value ? left.key < right.key : left.value > right.value
        }
        let top = ranked.prefix(nameTokenCount).map(\.key)
        return top.isEmpty ? moments[range.lowerBound].appName : top.joined(separator: " ")
    }
}
