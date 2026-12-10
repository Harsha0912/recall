import Foundation
import RecallCore

/// Turns a day of moments into the text the digest model reads.
///
/// Moments are grouped by hour, then by app in the order the app first
/// appeared that hour. Each app lists its window titles once each:
///
///     09:00
///     - Safari: Pull request 12; Issue 7
///     - Xcode: DigestInput.swift
///
/// A busy day is cut at whole lines so it fits the model's context.
public enum DigestInput {
    /// About 3,000 tokens, small enough for a local model on an 8 GB Mac.
    public static let maximumCharacters = 12_000

    /// The last line when lines were dropped to fit.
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

    /// The text on one line, so a window title can't start a line of its own
    /// that looks like an hour or an app.
    private static func oneLine(_ text: String) -> String {
        TerminalText.clean(text).trimmingCharacters(in: .whitespaces)
    }

    /// Returns the lines joined, or, when that is over `limit` characters,
    /// the whole lines that fit followed by `cutNote`. An hour is not left
    /// without any of its apps.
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
