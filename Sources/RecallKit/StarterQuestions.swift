import Foundation

public enum StarterQuestions {
    public static let limit = 3
    public static let maximumLength = 80
    static let readingOpening = "What did I find out about "
    static let sessionOpening = "Where did I leave off on "

    public static func make(clusters: [ReadingCluster], sessions: [WorkSession]) -> [String] {
        let readings = clusters.map(\.label)
        let works = sessions.sorted { $0.end > $1.end }.map(\.name)
        var questions: [String] = []
        var seen: Set<String> = []
        func add(_ opening: String, _ topic: String) {
            let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            guard questions.count < limit, !trimmed.isEmpty else { return }
            guard seen.insert(trimmed.lowercased()).inserted else { return }
            let room = maximumLength - opening.count - 1
            questions.append(opening + shortened(trimmed, toFit: room) + "?")
        }
        for index in 0..<max(readings.count, works.count) {
            if index < readings.count {
                add(readingOpening, readings[index])
            }
            if index < works.count {
                add(sessionOpening, works[index])
            }
        }
        return questions
    }

    static func shortened(_ topic: String, toFit room: Int) -> String {
        guard topic.count > room else { return topic }
        let head = topic.prefix(room)
        let kept = head.lastIndex(of: " ").map { head[..<$0] } ?? head.dropLast()
        return kept.trimmingCharacters(in: .whitespaces) + "…"
    }
}
