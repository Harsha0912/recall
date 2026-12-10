import Foundation

public enum DigestMarkdown {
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

    private static func bullets(_ items: [String]) -> [String] {
        guard !items.isEmpty else { return [emptySection, ""] }
        return items.map { "- \($0)" } + [""]
    }
}
