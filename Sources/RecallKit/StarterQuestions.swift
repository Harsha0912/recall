import Foundation

public enum StarterQuestions {
    public static let limit = 3
    public static let maximumLength = 80
    static let ellipsis = "…"

    public static func make(clusters: [ReadingCluster], sessions: [WorkSession]) -> [String] {
        let readings = clusters.map { (topic: $0.label, ask: readingQuestion) }
        let newest = sessions.sorted { $0.end > $1.end }
        let works = newest.map { (topic: $0.name, ask: sessionQuestion) }
        var questions: [String] = []
        var seen: Set<String> = []
        for (topic, ask) in alternate(readings, works) where questions.count < limit {
            let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            guard !trimmed.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            questions.append(fitted(trimmed, into: ask))
        }
        return questions
    }

    static func readingQuestion(_ topic: String) -> String {
        "What did I find out about \(topic)?"
    }

    static func sessionQuestion(_ topic: String) -> String {
        "Where did I leave off on \(topic)?"
    }

    private static func alternate<Item>(_ first: [Item], _ second: [Item]) -> [Item] {
        var merged: [Item] = []
        for index in 0..<max(first.count, second.count) {
            if index < first.count {
                merged.append(first[index])
            }
            if index < second.count {
                merged.append(second[index])
            }
        }
        return merged
    }

    private static func fitted(_ topic: String, into ask: (String) -> String) -> String {
        let whole = ask(topic)
        guard whole.count > maximumLength else { return whole }
        let room = maximumLength - (whole.count - topic.count) - ellipsis.count
        var cut = String(topic.prefix(max(0, room)))
        if let space = cut.lastIndex(of: " ") {
            cut = String(cut[..<space])
        }
        return ask(cut.trimmingCharacters(in: .whitespaces) + ellipsis)
    }
}
