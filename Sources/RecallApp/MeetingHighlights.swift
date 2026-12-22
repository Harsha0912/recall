import Foundation

enum MeetingHighlights {
    private enum Cue: String {
        case decision = "Possible decision"
        case action = "Possible action"
        case question = "Possible question"
        case context = "Context"

        init(_ text: String) {
            let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
                .split { !$0.isLetter && $0 != "'" }
            let phrase = " " + words.joined(separator: " ") + " "
            if text.contains("?") || text.contains("？") || text.contains("؟") {
                self = .question
            } else if words.contains("decided") || words.contains("agreed") {
                self = .decision
            } else if phrase.contains(" i will ") || phrase.contains(" we will ")
                || words.contains("i'll") || words.contains("we'll")
                || phrase.contains(" next step ")
            {
                self = .action
            } else {
                self = .context
            }
        }
    }

    static func draft(lines: [MeetingNotesLine], partial: Bool) -> String {
        var seen = Set<String>()
        var counts = [Cue: Int]()
        var highlights = [String]()
        var context = [String]()
        for line in lines {
            let quote = line.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard quote.utf8.count <= 960, quote.count <= 240,
                quote.contains(where: { $0.isLetter || $0.isNumber }),
                !quote.contains(where: { $0.isNewline }),
                line.time.timeIntervalSince1970.isFinite,
                line.stream == "Microphone" || line.stream == "System audio"
            else { continue }
            let key = quote.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(
                separator: " "
            )
            guard seen.insert(key).inserted else { continue }
            let cue = Cue(quote)
            guard counts[cue, default: 0] < (cue == .context ? 3 : 2) else { continue }
            counts[cue, default: 0] += 1
            let stamp = MeetingNotesRange.clock(line.time)
            let excerpt = "- \(cue.rawValue) [\(stamp) · \(line.stream)] “\(quote)”"
            if cue == .context {
                context.append(excerpt)
            } else {
                highlights.append(excerpt)
            }
        }

        highlights.append(contentsOf: context.prefix(max(0, 3 - highlights.count)))
        guard !highlights.isEmpty else { return "" }
        var heading = "Unverified excerpts for review. English cues may miss other languages."
        if partial { heading += " Only part of the transcript was available." }
        return ([heading] + highlights).joined(separator: "\n")
    }
}
