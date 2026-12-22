import Foundation
import NaturalLanguage

let mergeWays: Set<String> = ["bare", "neighbours", "apart", "reworded", "turns", "short", "ordinary", "spoken", "written"]

private let filler: Set<String> = [
    "a", "an", "the", "of", "to", "in", "on", "at", "for", "from", "with", "by", "about", "as", "and", "or", "if",
    "so", "not", "no", "is", "are", "was", "were", "be", "been", "has", "have", "had", "do", "does", "did", "can",
    "could", "should", "would", "will", "what", "when", "where", "who", "whom", "which", "why", "how", "that",
    "this", "these", "those", "it", "its", "i", "me", "my", "we", "us", "our", "you", "your", "he", "she", "they",
    "them", "their", "there", "some", "any", "much", "many", "again", "someone", "something", "thing", "kind", "sort",
]

func bare(_ question: String) -> String {
    let words = question.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    let kept = words.filter { !filler.contains($0.lowercased()) }
    return kept.isEmpty ? question : kept.joined(separator: " ")
}

func neighbours(_ question: String) -> [String] {
    guard let near = NLEmbedding.wordEmbedding(for: .english) else { fatalError("no word list on this Mac") }
    let words = bare(question).split(separator: " ").map(String.init)
    return (0..<3).map { turn in
        words.map { word in
            let found = near.neighbors(for: word.lowercased(), maximumCount: 3)
            return found.indices.contains(turn) ? found[turn].0 : word
        }.joined(separator: " ")
    }
}

func fuse(_ lists: [[[Double]]]) -> [[Double]] {
    var scores: [[Double]: Double] = [:]
    var order: [[Double]] = []
    for list in lists {
        for (place, hit) in list.enumerated() {
            if scores[hit] == nil { order.append(hit) }
            scores[hit, default: 0] += 1 / (10 + Double(place) + 1)
        }
    }
    return order.enumerated().sorted {
        (scores[$1.element]!, $0.offset) < (scores[$0.element]!, $1.offset)
    }.map(\.element)
}

func taken(_ lists: [[[Double]]]) -> [[Double]] {
    var seen: Set<[Double]> = []
    var kept: [[Double]] = []
    for place in 0..<(lists.map(\.count).max() ?? 0) {
        for list in lists where place < list.count {
            if seen.insert(list[place]).inserted { kept.append(list[place]) }
        }
    }
    return kept
}

extension Doors {
    func each(_ question: AskedQuestion) async throws -> [[Double]] {
        var hits: [[Double]] = []
        for (list, text) in ([question.q] + (question.versions ?? [])).enumerated() {
            hits += try await apps(text, 20).map { $0 + [Double(list)] }
        }
        return hits
    }

    func merged(_ way: String, _ question: AskedQuestion) async throws -> [[Double]] {
        let versions = question.versions ?? []
        if way == "apart" {
            return Array(
                taken([
                    try await apps(question.q, 20, kind: "screen"),
                    try await apps(question.q, 20, kind: "audio"),
                ]).prefix(10)
            )
        }
        let asked: [String]
        switch way {
        case "bare": asked = [question.q, bare(question.q)]
        case "neighbours": asked = [question.q] + neighbours(question.q)
        case "reworded", "turns": asked = [question.q] + versions
        case "short": asked = [question.q, versions[0]]
        case "ordinary": asked = [question.q, versions[1]]
        case "spoken": asked = [question.q, versions[2]]
        case "written": asked = [question.q, versions[3]]
        default: fatalError("way \(way)")
        }
        var lists: [[[Double]]] = []
        for text in asked { lists.append(try await apps(text, 20)) }
        return Array((way == "turns" ? taken(lists) : fuse(lists)).prefix(10))
    }
}
