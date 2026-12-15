import Foundation
import RecallCore
import RecallStorage

public enum SpeakerIntroductions {
    public static let conversationGap: TimeInterval = 10 * 60

    private struct Voice: Hashable {
        let conversation: Int
        let stream: AudioStream
        let speaker: String
    }

    private struct Claim: Hashable {
        let conversation: Int
        let name: String
    }

    private static let pattern: NSRegularExpression = {
        let lead = "(?:^|[.!?,;:]\\s*)"
        let filler = "(?:(?i:hi|hello|hey|yeah|yes|so|okay|ok|um|uh)[,\\s]+)*"
        let phrase = "(?i:i\\s+am|i['’]m|my\\s+name\\s+is|this\\s+is)\\s+"
        let name = "(\\p{Lu}\\p{Ll}{1,19})(?![\\p{L}'’-])"
        do {
            return try NSRegularExpression(pattern: lead + filler + phrase + name)
        } catch {
            fatalError("Speaker introduction pattern is bad: \(error)")
        }
    }()

    private static let notNames: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december", "today", "tomorrow", "yesterday",
        "sure", "sorry", "fine", "good", "great", "okay", "here", "there", "back", "done",
        "ready", "happy", "glad", "going", "gonna", "not", "just", "so", "very", "really",
        "still", "also", "the", "it", "that", "this", "what", "how", "why", "actually",
        "basically", "trying", "looking", "thinking", "saying", "talking", "working",
        "coming", "me", "him", "her", "us", "them", "an", "on", "in", "at", "all", "busy",
        "new", "late", "free", "english", "american", "indian", "british",
    ]

    public static func name(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
            let nameRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        let name = String(text[nameRange])
        return notNames.contains(name.lowercased()) ? nil : name
    }

    public static func named(_ records: [TranscriptRecord]) -> [TranscriptRecord] {
        let conversations = conversationIDs(records)
        let voices: [Voice?] = zip(records, conversations).map { record, conversation in
            record.speaker.map {
                Voice(conversation: conversation, stream: record.stream, speaker: $0)
            }
        }
        var claims: [Voice: Set<String>] = [:]
        for (record, voice) in zip(records, voices) {
            guard let voice, let name = Self.name(in: record.text) else { continue }
            claims[voice, default: []].insert(name)
        }
        var claimants: [Claim: Int] = [:]
        for (voice, names) in claims {
            for name in names {
                claimants[Claim(conversation: voice.conversation, name: name), default: 0] += 1
            }
        }
        var names: [Voice: String] = [:]
        for (voice, claimed) in claims {
            guard claimed.count == 1, let name = claimed.first,
                claimants[Claim(conversation: voice.conversation, name: name)] == 1
            else {
                continue
            }
            names[voice] = name
        }
        guard !names.isEmpty else { return records }
        return zip(records, voices).map { record, voice in
            guard let voice, let name = names[voice] else { return record }
            var renamed = record
            renamed.speaker = name
            return renamed
        }
    }

    private static func conversationIDs(_ records: [TranscriptRecord]) -> [Int] {
        let order = records.indices.sorted { records[$0].startedAt < records[$1].startedAt }
        var ids = Array(repeating: 0, count: records.count)
        var current = 0
        var lastEnd: Date?
        for index in order {
            let record = records[index]
            if let lastEnd, record.startedAt.timeIntervalSince(lastEnd) > conversationGap {
                current += 1
            }
            ids[index] = current
            lastEnd = max(lastEnd ?? record.endedAt, record.endedAt)
        }
        return ids
    }
}
