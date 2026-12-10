import AppKit

extension AppDelegate {
    func showClaudeSetup() {
        let setup = ClaudeSetup(
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            dataDirectory: dataDirectory
        )
        let alert = NSAlert()
        alert.messageText = "Connect Recall to Claude"
        alert.informativeText =
            "Run this command in Terminal once. Claude Code then starts Recall's MCP server "
            + "by itself, and Claude can search your history.\n\n\(setup.command)"
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setup.command, forType: .string)
    }
}
