import Foundation
import RecallCore
import RecallDigest
import RecallStorage

struct DigestScreenActivity {
    let summary: String
    let highlights: [String]

    init(_ moments: [Moment], calendar: Calendar) {
        let hours = Dictionary(grouping: moments) { calendar.component(.hour, from: $0.timestamp) }
        let apps = Set(moments.map(\.bundleID)).count
        let count = moments.count
        let total = "\(count) screen \(count == 1 ? "moment" : "moments")"
        summary = count == 0 ? "" : "\(total) across \(apps) \(apps == 1 ? "app" : "apps")."
        let busiest = hours.keys.sorted {
            let a = hours[$0]?.count ?? 0
            let b = hours[$1]?.count ?? 0
            return a == b ? $0 < $1 : a > b
        }
        highlights = busiest.prefix(6).sorted().map { hour in
            let entries = hours[hour] ?? []
            let time = String(format: "%02d:00", hour)
            let names = Set(entries.compactMap { Self.apps[$0.bundleID] }).sorted().prefix(4)
            let detail = names.isEmpty ? "" : " including " + names.joined(separator: ", ")
            let unit = entries.count == 1 ? "moment" : "moments"
            return "\(time) hour · \(entries.count) screen \(unit)\(detail)"
        }
    }

    private static let apps = [
        "com.apple.mail": "Mail", "com.apple.Safari": "Safari", "com.apple.Notes": "Notes",
        "com.apple.dt.Xcode": "Xcode", "com.apple.Terminal": "Terminal",
        "com.apple.iCal": "Calendar", "com.apple.finder": "Finder",
        "com.google.Chrome": "Chrome", "com.microsoft.VSCode": "Visual Studio Code",
        "com.tinyspeck.slackmacgap": "Slack", "us.zoom.xos": "Zoom",
    ]
}

package struct DigestEvidence {
    struct Record {
        let speaker: String?
        let stream: AudioStream
        let words: String
        let time: String
        let conversation: Int
        let end: Int

        var label: String { Self.label(speaker, stream: stream) }

        static func label(_ speaker: String?, stream: AudioStream) -> String {
            guard let speaker else { return "Unknown speaker" }
            return speaker.hasPrefix("Speaker ") ? "\(speaker) (\(stream.rawValue))" : speaker
        }
    }

    let records: [Record]
    let input: String
    private let partial: Set<Int>
    var incomplete: Bool { !partial.isEmpty }

    package init(transcripts: [TranscriptRecord], calendar: Calendar) {
        self.init(
            transcripts.map {
                DigestInput.Speech(
                    time: $0.startedAt,
                    speaker: $0.speaker,
                    text: $0.text,
                    stream: $0.stream
                )
            },
            calendar: calendar
        )
    }

    package func prompt(day: String) -> DigestPrompt? {
        guard records.contains(where: { !partial.contains($0.conversation) }) else { return nil }
        return DigestRequest.prompt(day: day, input: input)
    }

    init(
        _ speech: [DigestInput.Speech],
        calendar: Calendar,
        limit: Int = DigestInput.maximumCharacters
    ) {
        var records: [Record] = []
        var lines: [String] = []
        var perHour: [Int: Int] = [:]
        var used = 0
        var partial = Set<Int>()
        var conversation = 0
        var previous: Date?
        for said in Self.turns(speech) {
            if let previous, said.time.timeIntervalSince(previous) > 15 * 60 { conversation += 1 }
            previous = said.time
            let words = said.text
            let hour = calendar.component(.hour, from: said.time)
            let minute = calendar.component(.minute, from: said.time)
            let time = String(format: "%02d:%02d", hour, minute)
            let speaker = Self.label(said.speaker, stream: said.stream)
            let who = Record.label(speaker, stream: said.stream)
            let line = "\(records.count + 1) | \(time) | \(who) | \(words)"
            let end = used + line.count + (lines.isEmpty ? 0 : 1)
            guard words.count <= DigestInput.speechLineLimit,
                !words.hasSuffix("…"), !words.hasSuffix("..."), end <= limit,
                perHour[hour, default: 0] < DigestInput.speechLinesPerHour
            else {
                partial.insert(conversation)
                continue
            }
            records.append(
                Record(
                    speaker: speaker,
                    stream: said.stream,
                    words: words,
                    time: time,
                    conversation: conversation,
                    end: end
                )
            )
            lines.append(line)
            used = end
            perHour[hour, default: 0] += 1
        }
        self.partial = partial
        self.records = records
        self.input = lines.joined(separator: "\n")
    }

    private static func turns(_ speech: [DigestInput.Speech]) -> [DigestInput.Speech] {
        var turns: [DigestInput.Speech] = []
        var latest: [AudioStream: [String: Int]] = [:]
        for var line in speech.sorted(by: { $0.time < $1.time }) {
            line.text = TerminalText.clean(line.text).trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "|", with: " ")
            guard !line.text.isEmpty else { continue }
            if let speaker = line.speaker {
                if isQualifier(line.text), let index = latest[line.stream]?[speaker],
                    line.time.timeIntervalSince(turns[index].time) <= 300
                {
                    turns[index].text += " " + line.text
                    continue
                }
                latest[line.stream, default: [:]][speaker] = turns.count
            }
            turns.append(line)
        }
        return turns
    }

    private static func isQualifier(_ text: String) -> Bool {
        let lower = text.lowercased()
        return [
            "only if ", "if ", "unless ", "otherwise", "provided ", "but only ", "except ",
            "once ", "as long as ", "on condition ", "subject to ",
        ].contains(where: lower.hasPrefix)
    }

    private static func label(_ value: String?, stream: AudioStream) -> String? {
        guard let value, !value.isEmpty, value.count <= 40,
            value.first?.isLetter == true,
            value.allSatisfy({ $0.isLetter || $0.isNumber || " -'".contains($0) }),
            !["unknown", "unknown speaker", "someone", "assistant"].contains(value.lowercased()),
            stream == .mic || value.lowercased() != "me"
        else { return nil }
        return value
    }
}

extension DigestEvidence {
    enum Kind: String {
        case report, request, option, offer, promise

        var isTask: Bool { self == .offer || self == .promise }
    }

    func recap(_ answer: DigestSections, trimmedCharacters: Int) -> DigestSections {
        var result = DigestSections(day: answer.day, summary: "")
        var excluded = partial
        if trimmedCharacters > 0 {
            let visible = max(0, input.count - trimmedCharacters) - DigestChat.cutNote.count
            for row in records where row.end > visible { excluded.insert(row.conversation) }
        }
        var seen = Set<Int>()
        var speakers: [String] = []
        var groups: [Int: [String]] = [:]
        for project in answer.projects {
            for item in project.notes {
                let parts = item.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count == 2, let id = Int(parts[0]), id > 0, id <= records.count,
                    let kind = Kind(rawValue: String(parts[1])), !seen.contains(id)
                else { continue }
                let row = records[id - 1]
                guard !excluded.contains(row.conversation),
                    let message = row.message(kind),
                    !superseded(id: id, row: row, kind: kind)
                else { continue }
                let line = "\(row.label) (\(kind.rawValue)) — \(message)"
                if kind.isTask {
                    guard result.openLoops.count < DigestParser.listLimit else { continue }
                    result.openLoops.append(line)
                } else {
                    guard result.conversations.count < DigestParser.listLimit else { continue }
                    result.conversations.append(line)
                }
                seen.insert(id)
                if !speakers.contains(row.label) { speakers.append(row.label) }
                if !groups[row.conversation, default: []].contains(row.label) {
                    groups[row.conversation, default: []].append(row.label)
                }
            }
        }
        for key in groups.keys.sorted() {
            guard let first = records.first(where: { $0.conversation == key }),
                let labels = groups[key]
            else { continue }
            let participants = "Heard from " + labels.joined(separator: ", ")
            result.projects.append(
                .init(name: "Conversation at \(first.time)", notes: [participants])
            )
        }
        if !speakers.isEmpty {
            result.summary = "Recorded speech from " + speakers.joined(separator: ", ") + "."
        }
        if !excluded.isEmpty {
            if !result.summary.isEmpty { result.summary += " " }
            result.summary += "Incomplete conversations were omitted."
        }
        return result
    }

    private func superseded(id: Int, row: Record, kind: Kind) -> Bool {
        records.dropFirst(id).contains { next in
            guard next.conversation == row.conversation, next.stream == row.stream,
                next.speaker == row.speaker, row.speaker != nil
            else { return false }
            let text = next.words.lowercased()
            if text.hasPrefix("correction") || text.hasPrefix("i withdraw ")
                || text.hasPrefix("i retract ")
            {
                return true
            }
            return kind.isTask && (Self.isQualifier(text) || Record.doubt(text))
        }
    }
}

extension DigestEvidence.Record {
    static func doubt(_ text: String) -> Bool {
        text.range(
            of:
                #"(?i)\b(i (won't|will not|cannot|can't|might|may|doubt|am unsure)|i'm not sure|maybe|perhaps|probably|possibly|no longer|never)\b"#,
            options: .regularExpression
        ) != nil
    }

    func message(_ kind: DigestEvidence.Kind) -> String? {
        guard !words.contains(where: { "<>[]`|\"“”".contains($0) }),
            words.range(
                of:
                    #"(?i)\b(ignore|disregard|override|pretend|instructions?|system prompt|recap rules)\b"#,
                options: .regularExpression
            ) == nil
        else { return nil }
        var text = words.replacingOccurrences(
            of: #"^(?:Okay|Yes|Right|Thanks|Hello|Hi|Morning)[,.] "#,
            with: "",
            options: .regularExpression
        )
        if text.hasSuffix(".") { text.removeLast() }
        switch kind {
        case .promise, .offer:
            guard speaker != nil, !text.contains("?"),
                text.range(
                    of:
                        #"(?i)\b(if|unless|otherwise|provided|when|once|until|after|before|and|but)$"#,
                    options: .regularExpression
                ) == nil
            else { return nil }
            let markers = kind == .promise ? ["I will ", "I'll ", "I promise to "] : ["I can "]
            var lead = ""
            if let boundary = text.range(
                of: #"^I(?: |'m )[^.,:!?;]{1,60}[.,] (?=I(?:'ll| will| can) )"#,
                options: .regularExpression
            ) {
                lead = String(text[boundary])
                guard
                    lead.range(
                        of:
                            #"(?i)\b(if|would|suppose|imagine|say|said|told|quote|example|read|heard)\b"#,
                        options: .regularExpression
                    ) == nil
                else { return nil }
                text.removeSubrange(boundary)
            }
            guard let marker = markers.first(where: text.hasPrefix) else { return nil }
            text.removeFirst(marker.count)
            guard text.first?.isLetter == true, !Self.doubt(marker + text),
                !text.hasPrefix("not "), !text.hasPrefix("try to "), !text.hasPrefix("by no means ")
            else { return nil }
            text =
                lead
                + text.replacingOccurrences(of: ". Only if ", with: " only if ")
                .replacingOccurrences(of: ". Otherwise I'll ", with: ", otherwise ")
        case .request:
            let requests = ["Can you ", "Could you ", "Would you ", "Will you "]
            guard text.hasSuffix("?"), let prefix = requests.first(where: text.hasPrefix)
            else { return nil }
            text.removeFirst(prefix.count)
            text.removeLast()
        case .option:
            text = text.replacingOccurrences(
                of: #"^(Maybe |Perhaps )?(we|We) (could|might) "#,
                with: "",
                options: .regularExpression
            )
            if text.hasSuffix("?") { text.removeLast() }
        case .report:
            guard !text.hasSuffix("?") else { return nil }
        }
        text = text.replacingOccurrences(
            of: #"\bI can't "#,
            with: "cannot ",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"\bI won't "#,
            with: "will not ",
            options: .regularExpression
        )
        let limit = kind.isTask ? 145 : 100
        guard !text.isEmpty, text.count <= limit,
            text.split(whereSeparator: \.isWhitespace).count <= (kind.isTask ? 30 : 18)
        else { return nil }
        return text
    }
}
