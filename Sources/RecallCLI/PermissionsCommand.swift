import ArgumentParser

/// `recall permissions` prints how to grant the Accessibility permission.
struct PermissionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "permissions",
        abstract: "Show how to give Recall the Accessibility permission."
    )

    func run() {
        print(PermissionSteps.text)
    }
}

/// The grant steps, kept in one place so `capture` and `permissions` print
/// the same words.
enum PermissionSteps {
    static let text = """
        Recall reads screen text through the macOS Accessibility permission.

        For the menu bar app:
          1. Open System Settings > Privacy & Security > Accessibility.
          2. Click +, pick Recall.app (for example build/Recall.app), and click Open.
          3. Turn on the switch next to Recall.

        For the recall command in a terminal:
          macOS asks about the terminal app, not about recall. Add your terminal
          (Terminal, iTerm, or the app that runs your shell) to the same list and
          turn it on. Then quit and reopen the terminal.

        Check with: recall status
        """
}
