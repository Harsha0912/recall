import Testing

@testable import RecallCLI

@Test func theDeletePreviewSaysOlderCopiesGoToo() {
    #expect(
        DeleteCommand.preview(span: "15 minutes") == """
            This deletes everything Recall saved in the last 15 minutes, including pins.
            It also deletes your saved meeting notes from any call in that time.
            Recall also deletes any copies of your history it made on this Mac before an upgrade, \
            no matter how old they are.
            It cannot be undone. Run again with --yes to delete.
            """
    )
}
