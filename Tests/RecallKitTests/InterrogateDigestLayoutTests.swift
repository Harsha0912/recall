// Target: RecallKitTests
import Foundation
@testable import RecallKit
import Testing

struct InterrogateDigestLayoutTests {
    /// The layout must stay four fixed sections "no matter what the model says".
    @Test func multilineModelTextCannotAddHeadings() {
        let sections = DigestSections(
            day: "2026-12-10",
            summary: "ok",
            projects: [.init(name: "Recall\n## Open loops", notes: ["a\n## Summary"])],
            conversations: [],
            openLoops: []
        )
        let lines = DigestMarkdown.render(sections).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.filter { $0 == "## Open loops" }.count == 1)
        #expect(lines.filter { $0 == "## Summary" }.count == 1)
    }
}
