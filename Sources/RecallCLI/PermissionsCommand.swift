import ArgumentParser

/// `recall permissions` prints how to grant each macOS permission.
struct PermissionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "permissions",
        abstract: "Show how to give Recall its macOS permissions."
    )

    func run() {
        print(PermissionSteps.text)
    }
}

/// The grant steps, kept in one place so `capture` and `permissions` print
/// the same words.
enum PermissionSteps {
    static let text = """
        Recall uses three macOS permissions. Each one is a switch in
        System Settings > Privacy & Security.

        The quickest way: click the Recall icon in the menu bar and pick
        "Request permissions…". Recall asks for each missing one and opens
        the right page of System Settings.

        Accessibility (screen text):
          1. Open System Settings > Privacy & Security > Accessibility.
          2. Turn on Recall. If it is not listed, click +, pick Recall.app
             (for example build/Recall.app), and click Open.

        Screen & System Audio Recording (visual record):
          1. Open System Settings > Privacy & Security > Screen & System Audio Recording.
          2. Turn on Recall. If it is not listed, click +, pick Recall.app, and click Open.
          3. macOS asks to quit and reopen Recall. Click Quit & Reopen.

        Microphone (audio):
          1. Open System Settings > Privacy & Security > Microphone.
          2. Turn on Recall. It is listed once Recall has asked once, which
             "Request permissions…" does.

        For the recall command in a terminal:
          macOS asks about the terminal app, not about recall. For
          `recall capture`, add your terminal (Terminal, iTerm, or the app that
          runs your shell) to the Accessibility list, then quit and reopen it.

        Check with: recall status
        """
}
