import AppKit
import RecallKit

extension AppDelegate {
    func showClaudeSetup() {
        let setup = ClaudeSetup.forThisApp(dataDirectory: dataDirectory)
        let alert = NSAlert()
        alert.messageText = "Connect Recall to Claude Code"
        alert.informativeText =
            "Run this command in Terminal once. Claude Code then starts Recall's MCP server "
            + "by itself, and Claude can search your history."
        let command = NSTextField(wrappingLabelWithString: setup.command)
        command.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        command.preferredMaxLayoutWidth = 320
        command.frame.size = command.fittingSize
        alert.accessoryView = command
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setup.command, forType: .string)
    }
}
