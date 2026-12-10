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
            let title = moment.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let index = apps.firstIndex(where: { $0.name == moment.appName }) else {
                apps.append((moment.appName, title.isEmpty ? [] : [title]))
                continue
            }
            if !title.isEmpty, !apps[index].titles.contains(title) {
                apps[index].titles.append(title)
            }
        }
        finishHour()

        return capped(lines, at: maximumCharacters)
    }

    /// Returns the lines joined, or, when that is over `limit` characters,
    /// the whole lines that fit followed by `cutNote`.
    private static func capped(_ lines: [String], at limit: Int) -> String {
        let whole = lines.joined(separator: "\n")
        guard whole.count > limit else { return whole }
        var kept: [String] = []
        var used = cutNote.count
        for line in lines {
            used += line.count + 1
            guard used <= limit else { break }
            kept.append(line)
        }
        return (kept + [cutNote]).joined(separator: "\n")
    }
}
