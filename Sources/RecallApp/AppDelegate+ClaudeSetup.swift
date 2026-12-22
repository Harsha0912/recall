import AppKit
import RecallKit

extension AppDelegate {
    func showClaudeSetup() {
        guard let setup = ClaudeSetup.forThisApp(dataDirectory: dataDirectory) else { return }
        let alert = NSAlert()
        alert.messageText = "Connect Recall to Claude Code"
        alert.informativeText =
            "This Terminal command adds a user-level Recall entry. If you already have one, "
            + "Claude Code keeps it. Check it with claude mcp get recall. "
            + "Claude Code can send results to its provider. "
            + "After setup, start a new session and go to \(FirstSearchCheck.location)."
        let command = NSTextField(wrappingLabelWithString: setup.command)
        command.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        command.preferredMaxLayoutWidth = 320
        command.frame.size = command.fittingSize
        alert.accessoryView = command
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        AskedWindow.comeForward()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setup.command, forType: .string)
    }
}
