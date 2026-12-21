import Foundation

struct AskQuestion: Equatable, Sendable {
    struct Term: Equatable, Sendable {
        let shown: String
        let search: String
        let pieces: [String]
        let prefix: Bool
        let weight: Double
    }

    struct Time: Equatable, Sendable {
        let said: String
        let since: Date
        let until: Date
        var stated: [String] = []
    }

    enum Source: String, Sendable {
        case screen, audio
    }

    enum Wording: String, CaseIterable, Sendable {
        case proposal, decision, correction, declined
    }

    var phrases: [Term] = []
    var terms: [Term] = []
    var time: Time?
    var source: Source?
    var negated = false
    var asksWho = false
    var wording: Set<Wording> = []
    var wantsToSee = false
    var wantsSequence = false

    static let maxPhrases = 3
    static let maxTerms = 8

    init(_ text: String, now: Date, zone: TimeZone) {
        var rest = String.UnicodeScalarView()
        var quoted: [String] = []
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if let close = Self.quotes[scalar], Self.boundary(scalars, index - 1),
                let end = scalars.indices.dropFirst(index + 1).first(where: {
                    scalars[$0] == close && Self.boundary(scalars, $0 + 1)
                })
            {
                quoted.append(String(String.UnicodeScalarView(scalars[(index + 1)..<end])))
                rest.append(" ")
                index = end + 1
                continue
            }
            rest.append(scalar)
            index += 1
        }
        for phrase in quoted {
            let pieces = Self.fold(phrase)
            guard phrases.count < Self.maxPhrases, !pieces.isEmpty,
                !phrases.contains(where: { $0.pieces == pieces })
            else { continue }
            let joined = pieces.joined(separator: " ")
            phrases.append(
                Term(shown: joined, search: joined, pieces: pieces, prefix: false, weight: 3)
            )
        }

        var words: [(raw: String, key: String, first: Bool)] = []
        var sentenceStart = true
        let plain = String(rest).replacingOccurrences(of: "\u{2019}", with: "'")
        for chunk in plain.split(whereSeparator: \.isWhitespace) {
            let starts = sentenceStart
            sentenceStart = chunk.last.map { ".?!:;".contains($0) } ?? false
            var raw = String(chunk).trimmingCharacters(in: Self.edges)
            if raw.lowercased().hasSuffix("'s") { raw = String(raw.dropLast(2)) }
            let key = Self.fold(raw).joined(separator: " ")
            guard !key.isEmpty else { continue }
            words.append((raw, key, starts))
        }

        let keys = words.map(\.key)
        var used = Set<Int>()
        if let found = Self.time(in: keys, raws: words.map(\.raw), now: now, zone: zone) {
            time = found.time
            used.formUnion(found.used)
        }
        var negatedAt: Int?
        for (position, key) in keys.enumerated() where !used.contains(position) {
            let joined = key.hasSuffix(" t") ? String(key.dropLast(2)) + "t" : key
            if Self.negations.contains(joined) {
                negated = true
                negatedAt = position
                used.insert(position)
                continue
            }
            if ["who", "whom", "whose"].contains(key) { asksWho = true }
            if Self.seeing.contains(key) { wantsToSee = true }
            if Self.sequence.contains(key) { wantsSequence = true }
            for (kind, set) in Self.questionWording where set.contains(key) {
                wording.insert(kind)
            }
            if let hinted = Self.sourceWords[key], negatedAt.map({ position - $0 > 3 }) ?? true {
                source = source == nil || source == hinted ? hinted : nil
            }
            if Self.stopwords.contains(key) || Self.sourceVerbs.contains(key) {
                used.insert(position)
            }
        }
        if wording.contains(.decision) { wording.insert(.correction) }

        var found: [Term] = []
        for (position, word) in words.enumerated() where !used.contains(position) {
            let term = Self.term(word.raw, key: word.key, first: word.first)
            guard let index = found.firstIndex(where: { $0.pieces == term.pieces }) else {
                found.append(term)
                continue
            }
            let kept = found[index]
            found[index] = Term(
                shown: kept.shown,
                search: kept.search,
                pieces: kept.pieces,
                prefix: kept.prefix,
                weight: max(kept.weight, term.weight)
            )
        }
        if found.count > Self.maxTerms {
            let ranked = found.indices.sorted {
                let left = (found[$0].weight, found[$0].pieces.joined().count, -$0)
                let right = (found[$1].weight, found[$1].pieces.joined().count, -$1)
                return left > right
            }
            let kept = Set(ranked.prefix(Self.maxTerms))
            found = found.indices.filter(kept.contains).map { found[$0] }
        }
        terms = found
    }

    var isEmpty: Bool { phrases.isEmpty && terms.isEmpty }

    static func fold(_ text: String) -> [String] {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        ).lowercased()
        return folded.unicodeScalars.split { !isWordPart($0) }.map {
            String(String.UnicodeScalarView($0))
        }
    }

    static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber,
            .otherNumber, .privateUse:
            return true
        default:
            return false
        }
    }

    private static func term(_ raw: String, key: String, first: Bool) -> Term {
        let pieces = key.split(separator: " ").map(String.init)
        let letters = raw.unicodeScalars.allSatisfy { $0.properties.isAlphabetic }
        let mixed = !letters && raw.unicodeScalars.contains { $0.properties.isAlphabetic }
        let identifier = mixed || pieces.count > 1 || raw.dropFirst().contains(where: \.isUppercase)
        let proper = letters && !first && raw.first?.isUppercase == true
        guard letters, !identifier, !proper else {
            let weight: Double = identifier ? 3 : proper ? 2 : 1.5
            return Term(shown: raw, search: raw, pieces: pieces, prefix: false, weight: weight)
        }
        let weight: Double = wordingWords.contains(key) ? 0.5 : 1
        var stem = key
        for suffix in ["ing", "ed", "es", "s"] where stem.hasSuffix(suffix) {
            let cut = String(stem.dropLast(suffix.count))
            if cut.count >= 4, !(suffix == "s" && cut.hasSuffix("s")) {
                stem = cut
                break
            }
        }
        guard stem.count >= 4 else {
            return Term(shown: raw, search: key, pieces: [key], prefix: false, weight: weight)
        }
        return Term(shown: raw, search: stem + "*", pieces: [stem], prefix: true, weight: weight)
    }

    private static let quotes: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{201C}": "\u{201D}", "\"": "\"", "\u{2018}": "\u{2019}", "`": "`",
        "\u{00AB}": "\u{00BB}", "\u{300C}": "\u{300D}",
    ]

    private static func boundary(_ scalars: [Unicode.Scalar], _ index: Int) -> Bool {
        guard scalars.indices.contains(index) else { return true }
        return !isWordPart(scalars[index])
    }

    private static let edges = CharacterSet.punctuationCharacters.union(.symbols)
        .subtracting(CharacterSet(charactersIn: "#@$%&+"))

    private struct Found {
        let time: Time
        let used: Set<Int>
    }

    private static let weekdays = [
        "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
    ]

    private static let months = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december",
    ]

    private static func month(_ word: String) -> Int? {
        guard word.count >= 3 else { return nil }
        return months.firstIndex { $0 == word || (word.count <= 4 && $0.hasPrefix(word)) }
            .map { $0 + 1 }
    }

    private static func dayNumber(_ word: String) -> Int? {
        var digits = word
        for suffix in ["st", "nd", "rd", "th"] where digits.hasSuffix(suffix) {
            digits = String(digits.dropLast(2))
        }
        guard let day = Int(digits), (1...31).contains(day) else { return nil }
        return day
    }

    private static func clock(_ keys: [String], _ raws: [String], at index: Int)
        -> (hour: Int, minute: Int, used: [Int])?
    {
        let key = keys[index]
        let next = keys.indices.contains(index + 1) ? keys[index + 1] : nil
        if key == "noon" { return (12, 0, [index]) }
        if key == "midnight" { return (0, 0, [index]) }
        var parts = key.split(separator: " ").map(String.init)
        var used = [index]
        var half: String?
        if let last = parts.last, last.hasSuffix("am") || last.hasSuffix("pm") {
            half = String(last.suffix(2))
            parts[parts.count - 1] = String(last.dropLast(2))
        } else if let next, next == "am" || next == "pm" {
            half = next
            used.append(index + 1)
        }
        guard (1...2).contains(parts.count), parts.count == 1 || raws[index].contains(":"),
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
            var hour = Int(parts[0]), parts[0].count <= 2
        else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) ?? 99 : 0
        guard parts.count == 2 ? parts[1].count == 2 : half != nil, minute < 60 else { return nil }
        if let half {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (half == "pm" ? 12 : 0)
        }
        guard hour < 24 else { return nil }
        return (hour, minute, used)
    }

    private static let counts: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "couple": 2, "few": 3,
    ]

    private static func time(in keys: [String], raws: [String], now: Date, zone: TimeZone)
        -> Found?
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int, from start: Date = today) -> Date {
            calendar.date(byAdding: .day, value: offset, to: start) ?? start
        }
        func hour(_ value: Int, of start: Date) -> Date {
            calendar.date(bySettingHour: value, minute: 0, second: 0, of: start) ?? start
        }
        func year(at position: Int) -> Int? {
            guard keys.indices.contains(position), keys[position].count == 4,
                let value = Int(keys[position]), (1900...2200).contains(value)
            else { return nil }
            return value
        }
        func date(_ year: Int, _ month: Int, _ number: Int) -> Date? {
            guard
                let start = calendar.date(
                    from: DateComponents(year: year, month: month, day: number)
                ),
                calendar.component(.year, from: start) == year,
                calendar.component(.month, from: start) == month,
                calendar.component(.day, from: start) == number
            else { return nil }
            return start
        }
        var window: (said: [Int], since: Date, until: Date)?
        var dayLevel = false
        var absolute = false
        for (index, key) in keys.enumerated() where window == nil {
            let next = keys.indices.contains(index + 1) ? keys[index + 1] : nil
            let previous = index > 0 ? keys[index - 1] : nil
            let after = keys.indices.contains(index + 2) ? keys[index + 2] : nil
            if key == "day", next == "before", after == "yesterday" {
                window = ([index, index + 1, index + 2], day(-2), day(-1))
                dayLevel = true
                break
            }
            switch (key, next) {
            case ("today", _):
                window = ([index], today, day(1))
                dayLevel = true
            case ("yesterday", _):
                window = ([index], day(-1), today)
                dayLevel = true
            case ("tonight", _):
                window = ([index], hour(17, of: today), day(1))
            case ("last", "night"):
                window = ([index, index + 1], hour(17, of: day(-1)), hour(6, of: today))
            case ("this", "morning"), ("earlier", "morning"):
                window = ([index, index + 1], today, hour(12, of: today))
            case ("this", "afternoon"):
                window = ([index, index + 1], hour(12, of: today), hour(17, of: today))
            case ("this", "evening"):
                window = ([index, index + 1], hour(17, of: today), day(1))
            case ("earlier", "today"):
                window = ([index, index + 1], today, now)
            case ("this", "week"):
                let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? day(-7)
                window = ([index, index + 1], start, day(1))
            case ("last", "week"), ("past", "week"):
                window = ([index, index + 1], day(-7), today)
            default:
                break
            }
            if window != nil { break }
            if let weekday = weekdays.firstIndex(of: key) {
                let current = calendar.component(.weekday, from: now) - 1
                var back = (current - weekday + 7) % 7
                if back == 0, previous == "last" { back = 7 }
                let start = day(-back)
                let said = previous == "last" || previous == "on" ? [index - 1, index] : [index]
                window = (said, start, day(1, from: start))
                dayLevel = true
            } else if key == "ago", index >= 2,
                let amount = Int(keys[index - 2]) ?? counts[keys[index - 2]]
            {
                let said = [index - 2, index - 1, index]
                let span: TimeInterval
                switch keys[index - 1] {
                case "minute", "minutes", "min", "mins": span = 60
                case "hour", "hours": span = 3_600
                case "week", "weeks": span = 7 * 86_400
                case "day", "days":
                    let start = day(-amount)
                    window = (said, start, day(1, from: start))
                    dayLevel = true
                    continue
                default: continue
                }
                let middle = now.addingTimeInterval(-Double(amount) * span)
                let margin = max(span, Double(amount) * span / 2)
                window = (
                    said, middle.addingTimeInterval(-margin), middle.addingTimeInterval(margin)
                )
            } else if let date = isoDay(key, calendar) {
                window = ([index], date, day(1, from: date))
                absolute = true
                dayLevel = true
            } else if let month = month(key) {
                var said: [Int] = []
                var number: Int?
                var places: [Int] = []
                if let next, let value = dayNumber(next) {
                    number = value
                    said = [index, index + 1]
                    places = [index + 2, index - 1]
                } else if let previous, let value = dayNumber(previous) {
                    number = value
                    said = [index - 1, index]
                    places = [index + 1, index - 2]
                }
                guard let number else { continue }
                if let place = places.first(where: { year(at: $0) != nil }),
                    let stated = year(at: place)
                {
                    guard let start = date(stated, month, number) else { continue }
                    window = (said + [place], start, day(1, from: start))
                    absolute = true
                    dayLevel = true
                    continue
                }
                let current = calendar.component(.year, from: now)
                for candidate in [current, current - 1] {
                    guard let start = date(candidate, month, number), start <= now else { continue }
                    window = (said, start, day(1, from: start))
                    absolute = true
                    dayLevel = true
                    break
                }
            }
        }
        var clockAt: (hour: Int, minute: Int, used: [Int])?
        var clocked = false
        for index in keys.indices where clockAt == nil && !(window?.said.contains(index) ?? false) {
            clockAt = clock(keys, raws, at: index)
        }
        if let clockAt {
            clocked = true
            let base = dayLevel ? window?.since ?? today : today
            var moment =
                calendar.date(
                    bySettingHour: clockAt.hour,
                    minute: clockAt.minute,
                    second: 0,
                    of: base
                ) ?? base
            if !dayLevel, moment > now { moment = day(-1, from: moment) }
            let said = (dayLevel ? window?.said ?? [] : []) + clockAt.used
            window = (said, moment.addingTimeInterval(-3_600), moment.addingTimeInterval(3_600))
        }
        guard let window else { return nil }
        let words = window.said.sorted().map { keys[$0] }.joined(separator: " ")
        let containsNow = window.since <= now && now < window.until
        let until =
            containsNow ? max(now, window.since.addingTimeInterval(1)) : window.until
        return Found(
            time: Time(
                said: words,
                since: window.since,
                until: until,
                stated: absolute && !clocked
                    ? window.said.sorted().flatMap {
                        keys[$0].split(separator: " ").map(String.init)
                    } : []
            ),
            used: Set(window.said)
        )
    }

    private static func isoDay(_ key: String, _ calendar: Calendar) -> Date? {
        let parts = key.split(separator: " ")
        guard parts.count == 3, parts[0].count == 4, parts[1].count <= 2, parts[2].count <= 2,
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
            calendar.component(.month, from: date) == month,
            calendar.component(.day, from: date) == day
        else { return nil }
        return date
    }

    private static let negations: Set<String> = [
        "not", "no", "never", "without", "none", "nothing", "neither", "nor", "isnt", "didnt",
        "wasnt", "dont", "doesnt", "havent", "hasnt", "werent", "cant", "couldnt", "wont",
        "wouldnt", "shouldnt", "arent", "hadnt", "aint", "nobody", "nowhere",
    ]

    private static let seeing: Set<String> = [
        "show", "see", "look", "looked", "looks", "screenshot", "image", "picture", "photo",
        "visible", "display", "displayed", "appear", "appeared",
    ]

    private static let sequence: Set<String> = [
        "play", "replay", "playback", "rewatch", "rewind", "steps", "sequence", "walkthrough",
    ]

    private static let sourceWords: [String: Source] = [
        "said": .audio, "say": .audio, "says": .audio, "saying": .audio, "told": .audio,
        "mentioned": .audio, "mention": .audio, "heard": .audio, "hear": .audio, "spoke": .audio,
        "speak": .audio, "spoken": .audio, "talked": .audio, "talk": .audio, "talking": .audio,
        "call": .audio, "meeting": .audio, "voice": .audio, "speech": .audio, "transcript": .audio,
        "play": .audio, "listen": .audio, "audio": .audio,
        "saw": .screen, "seen": .screen, "screen": .screen, "page": .screen, "window": .screen,
        "tab": .screen, "website": .screen, "site": .screen, "typed": .screen, "read": .screen,
        "email": .screen, "document": .screen, "doc": .screen, "slide": .screen,
    ]

    private static let sourceVerbs: Set<String> = [
        "said", "say", "says", "saying", "told", "mentioned", "mention", "heard", "hear", "spoke",
        "speak", "spoken", "talked", "talking", "listen", "play", "saw", "seen", "see", "look",
        "looked", "show", "typed", "read", "screen", "page", "window", "tab", "website", "site",
        "transcript", "speech", "voice", "audio", "screenshot", "image", "picture",
    ]

    private static let questionWording: [(Wording, Set<String>)] = [
        (
            .proposal,
            [
                "propose", "proposed", "proposal", "suggest", "suggested", "suggestion",
                "recommend", "recommended", "recommendation", "draft", "idea", "pitch", "pitched",
            ]
        ),
        (
            .decision,
            [
                "decide", "decided", "decision", "agree", "agreed", "agreement", "approve",
                "approved", "approval", "final", "finally", "choose", "chose", "chosen", "settle",
                "settled", "confirm", "confirmed", "pick", "picked",
            ]
        ),
        (
            .correction,
            [
                "corrected", "correction", "revised", "revision", "updated", "latest", "changed",
                "replaced", "superseded",
            ]
        ),
        (.declined, ["rejected", "declined", "vetoed", "refused"]),
    ]

    private static let wordingWords = Set(questionWording.flatMap(\.1))

    static let recordWording: [(Wording, Set<String>)] = [
        (
            .correction,
            [
                "corrected", "correction", "corrects", "revised", "revision", "replaced",
                "replaces", "superseded", "supersedes", "withdrawn", "withdrew", "retracted",
                "reverted", "instead", "rescheduled", "amended", "erratum",
            ]
        ),
        (.declined, ["rejected", "declined", "vetoed", "refused"]),
        (
            .decision,
            [
                "decided", "decision", "agreed", "approved", "approval", "confirmed", "final",
                "finalized", "settled", "chose", "chosen", "accepted", "ratified",
            ]
        ),
        (
            .proposal,
            [
                "proposal", "propose", "proposed", "proposes", "suggest", "suggested",
                "suggestion", "draft", "maybe", "tentative", "idea", "pitch", "pitched",
                "considering", "recommend", "recommended", "recommends", "recommendation",
            ]
        ),
    ]

    private static let stopwords: Set<String> = [
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "from", "by", "with", "about",
        "into", "onto", "over", "and", "or", "but", "if", "then", "than", "so", "that", "this",
        "these", "those", "it", "its", "i", "me", "my", "mine", "we", "us", "our", "ours", "you",
        "your", "he", "him", "she", "her", "they", "them", "their", "his", "there", "here",
        "what", "when", "where", "who", "whom", "whose", "which", "why", "how", "did", "do",
        "does", "done", "was", "were", "is", "are", "am", "be", "been", "being", "any", "some",
        "all", "can", "could", "would", "should", "will", "shall", "may", "might", "must", "have",
        "has", "had", "get", "got", "find", "tell", "give", "remember", "recall", "please",
        "exact", "exactly", "phrase", "evidence", "happened", "happen", "just", "still", "also",
        "really", "ever", "yet", "again", "go", "goes", "went", "gone", "anything", "something",
        "everything", "thing", "things", "much", "many", "very", "too", "as", "whether", "else",
        "ok", "okay", "know", "think", "thought", "wonder", "maybe", "prove", "use", "using",
        "s", "t", "re", "ve", "ll", "d",
    ]
}
