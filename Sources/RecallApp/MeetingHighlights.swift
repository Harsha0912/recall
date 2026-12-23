import Foundation

enum MeetingHighlights {
    enum Cue: String {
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

    struct Pick {
        let cue: Cue
        let line: MeetingNotesLine
        let quote: String
    }

    static func warning(partial: Bool) -> String {
        "Unverified excerpts for review. English cues may miss other languages."
            + (partial ? " Only part of the transcript was available." : "")
    }

    static func draft(lines: [MeetingNotesLine], partial: Bool) -> String {
        let picks = picks(lines: lines)
        guard !picks.isEmpty else { return "" }
        let excerpts = picks.map { pick in
            let stamp = MeetingNotesRange.stamp(pick.line.time)
            return "- \(pick.cue.rawValue) [\(stamp) · \(pick.line.stream)] “\(pick.quote)”"
        }
        return ([warning(partial: partial)] + excerpts).joined(separator: "\n")
    }

    static func picks(lines: [MeetingNotesLine]) -> [Pick] {
        var seen = Set<String>()
        var counts = [Cue: Int]()
        var highlights = [Pick]()
        var context = [Pick]()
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
            let pick = Pick(cue: cue, line: line, quote: quote)
            if cue == .context {
                context.append(pick)
            } else {
                highlights.append(pick)
            }
        }

        highlights.append(contentsOf: context.prefix(max(0, 3 - highlights.count)))
        return highlights
    }
}
