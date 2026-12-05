import RecallKit
import Testing

@Test func fullDigestMatchesTheFixedLayout() {
    let sections = DigestSections(
        day: "2026-11-28",
        summary: "Mostly worked on the digest and reviewed two pull requests.",
        projects: [
            DigestSections.Project(
                name: "Recall",
                notes: ["Wrote the digest template", "Reviewed the redaction PR"]
            ),
            DigestSections.Project(name: "Taxes", notes: ["Filled in the first form"]),
        ],
        conversations: ["Call with Harsha about milestone 2"],
        openLoops: ["Reply to the review comments", "Send the form by Friday"]
    )

    let expected = """
        # Digest for 2026-11-28

        ## Summary

        Mostly worked on the digest and reviewed two pull requests.

        ## By project

        ### Recall

        - Wrote the digest template
        - Reviewed the redaction PR

        ### Taxes

        - Filled in the first form

        ## Conversations

        - Call with Harsha about milestone 2

        ## Open loops

        - Reply to the review comments
        - Send the form by Friday

        """

    #expect(DigestMarkdown.render(sections) == expected)
}

@Test func emptySectionsStillShowEveryHeading() {
    let sections = DigestSections(day: "2026-11-29", summary: "  ")

    let expected = """
        # Digest for 2026-11-29

        ## Summary

        Nothing to note.

        ## By project

        Nothing to note.

        ## Conversations

        Nothing to note.

        ## Open loops

        Nothing to note.

        """

    #expect(DigestMarkdown.render(sections) == expected)
}
