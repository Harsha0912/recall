import Foundation

/// Turns a day's `DigestSections` into the Markdown written to
/// `~/Recall/digests/YYYY-MM-DD.md`.
///
/// It is a pure function with no files or dates involved, so a test can
/// check the exact text.
public enum DigestMarkdown {
    /// Shown under a heading that has nothing in it, so every digest has
    /// the same four sections.
    static let emptySection = "Nothing to note."

    public static func render(_ sections: DigestSections) -> String {
        var lines = ["# Digest for \(sections.day)", ""]

        lines += ["## Summary", ""]
        let summary = sections.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(summary.isEmpty ? emptySection : summary)
        lines.append("")

        lines += ["## By project", ""]
        if sections.projects.isEmpty {
            lines += [emptySection, ""]
        }
        for project in sections.projects {
            lines += ["### \(project.name)", ""]
            lines += bullets(project.notes)
        }

        lines += ["## Conversations", ""]
        lines += bullets(sections.conversations)

        lines += ["## Open loops", ""]
        lines += bullets(sections.openLoops)

        return lines.joined(separator: "\n")
    }

    /// A bulleted list followed by a blank line, or the empty note if the
    /// list has nothing in it.
    private static func bullets(_ items: [String]) -> [String] {
        guard !items.isEmpty else { return [emptySection, ""] }
        return items.map { "- \($0)" } + [""]
    }
}
