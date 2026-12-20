import AppKit
import RecallKit

extension AppDelegate {
    func showClaudeSetup() {
        guard let setup = ClaudeSetup.forThisApp(dataDirectory: dataDirectory) else { return }
        let alert = NSAlert()
        alert.messageText = "Connect Recall to Claude Code"
        alert.informativeText =
            "Run this command in Terminal once to add Recall. Claude Code can send results "
            + "to its model provider. Start a new session, then go to \(FirstSearchCheck.location)."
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
