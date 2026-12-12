import Foundation
import RecallCore

public enum DigestInput {
    public static let maximumCharacters = 12_000

    static let cutNote = "(The rest of the day was cut to fit.)"

    public struct Speech: Equatable, Sendable {
        public var time: Date
        public var speaker: String?
        public var text: String

        public init(time: Date, speaker: String?, text: String) {
            self.time = time
            self.speaker = speaker
            self.text = text
        }
    }

    static let speechLineLimit = 240
    static let speechLinesPerHour = 12

    public static func text(
        for moments: [Moment],
        speech: [Speech] = [],
        calendar: Calendar = .current,
        maximumCharacters: Int = maximumCharacters
    ) -> String {
        var appsByHour: [Int: [(name: String, titles: [String])]] = [:]
        for moment in moments.sorted(by: { $0.timestamp < $1.timestamp }) {
            let hour = calendar.component(.hour, from: moment.timestamp)
            var apps = appsByHour[hour, default: []]
            let name = oneLine(moment.appName)
            let title = oneLine(moment.windowTitle)
            if let index = apps.firstIndex(where: { $0.name == name }) {
                if !title.isEmpty, !apps[index].titles.contains(title) {
                    apps[index].titles.append(title)
                }
            } else {
                apps.append((name, title.isEmpty ? [] : [title]))
            }
            appsByHour[hour] = apps
        }
        var speechByHour: [Int: [String]] = [:]
        for said in speech.sorted(by: { $0.time < $1.time }) {
            let words = oneLine(said.text)
            guard !words.isEmpty else { continue }
            let hour = calendar.component(.hour, from: said.time)
            guard speechByHour[hour, default: []].count < speechLinesPerHour else { continue }
            let who = said.speaker.map(oneLine).flatMap { $0.isEmpty ? nil : $0 } ?? "someone"
            speechByHour[hour, default: []].append(
                "- Said by \(who): \(shortened(words, to: speechLineLimit))"
            )
        }

        var lines: [String] = []
        for hour in Set(appsByHour.keys).union(speechByHour.keys).sorted() {
            lines.append(String(format: "%02d:00", hour))
            for app in appsByHour[hour] ?? [] {
                let titles = app.titles.joined(separator: "; ")
                lines.append(titles.isEmpty ? "- \(app.name)" : "- \(app.name): \(titles)")
            }
            lines += speechByHour[hour] ?? []
        }
        return capped(lines, at: maximumCharacters)
    }

    private static func shortened(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }

    private static func oneLine(_ text: String) -> String {
        TerminalText.clean(text).trimmingCharacters(in: .whitespaces)
    }

    private static func capped(_ lines: [String], at limit: Int) -> String {
        guard limit > 0 else { return "" }
        let whole = lines.joined(separator: "\n")
        guard whole.count > limit else { return whole }
        guard limit >= cutNote.count else { return "" }
        var kept: [String] = []
        var used = cutNote.count
        for line in lines {
            used += line.count + 1
            guard used <= limit else { break }
            kept.append(line)
        }
        if let last = kept.last, !last.hasPrefix("- ") {
            kept.removeLast()
        }
        return (kept + [cutNote]).joined(separator: "\n")
    }
}
