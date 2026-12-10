import Foundation
import RecallCore

public enum DigestInput {
    public static let maximumCharacters = 12_000

    static let cutNote = "(The rest of the day was cut to fit.)"

    public static func text(
        for moments: [Moment],
        calendar: Calendar = .current,
        maximumCharacters: Int = maximumCharacters
    ) -> String {
        var lines: [String] = []
        var hour: Int?
        var apps: [(name: String, titles: [String])] = []

        func finishHour() {
            guard let hour else { return }
            lines.append(String(format: "%02d:00", hour))
            for app in apps {
                let titles = app.titles.joined(separator: "; ")
                lines.append(titles.isEmpty ? "- \(app.name)" : "- \(app.name): \(titles)")
            }
        }

        for moment in moments.sorted(by: { $0.timestamp < $1.timestamp }) {
            let momentHour = calendar.component(.hour, from: moment.timestamp)
            if momentHour != hour {
                finishHour()
                hour = momentHour
                apps = []
            }
            let name = oneLine(moment.appName)
            let title = oneLine(moment.windowTitle)
            guard let index = apps.firstIndex(where: { $0.name == name }) else {
                apps.append((name, title.isEmpty ? [] : [title]))
                continue
            }
            if !title.isEmpty, !apps[index].titles.contains(title) {
                apps[index].titles.append(title)
            }
        }
        finishHour()

        return capped(lines, at: maximumCharacters)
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
