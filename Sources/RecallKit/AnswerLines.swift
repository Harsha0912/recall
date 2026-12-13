import Foundation

public enum AnswerLines {
    public static let maxCharacters = 240

    public static func excerpt(of text: String, for query: String) -> String? {
        let wanted = words(in: query)
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var best: (index: Int, score: Int)?
        for (index, line) in lines.enumerated() {
            let score = words(in: line).intersection(wanted).count
            if score > (best?.score ?? 0) {
                best = (index, score)
            }
        }
        guard let best else { return nil }
        let around = lines[max(best.index - 1, 0)...min(best.index + 1, lines.count - 1)]
            .joined(separator: " / ")
        return [around, lines[best.index]].first { $0.count <= maxCharacters }
    }

    static func words(in text: String) -> Set<String> {
        Set(
            text.lowercased().split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count > 1 }
                .map(String.init)
        )
    }
}
