import AppKit
import RecallKit

extension AppDelegate {
    func showClaudeSetup() {
        guard let setup = ClaudeSetup.forThisApp(dataDirectory: dataDirectory) else { return }
        let alert = NSAlert()
        alert.messageText = "Connect Recall to Claude Code"
        alert.informativeText =
            "Run this command in Terminal once. Then ask in a new Claude Code session: "
            + "\"What have I been working on?\" Choose Allow when Claude asks to use Recall."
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
