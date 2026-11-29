import AppKit
import ArgumentParser
import RecallScreen

/// `recall visual check-exclusion` shows a magenta square for a second and
/// checks that Recall's capture filter leaves it out of the picture.
///
/// The square belongs to this process, and the filter leaves out Recall's
/// own process the same way it leaves out an excluded app. So if the square
/// is in the unfiltered screenshot and missing from the filtered one, the
/// filter really removes windows. Needs the Screen Recording permission.
struct VisualCheckExclusionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check-exclusion",
        abstract: "Check on the real screen that the capture filter removes a window."
    )

    func run() throws {
        guard CGPreflightScreenCaptureAccess() else {
            print("This needs the Screen Recording permission for the app running it.")
            throw ExitCode.failure
        }
        let result = try MainActor.assumeIsolated {
            let window = Self.showMagentaSquare()
            defer { window.close() }
            // Give the window server a moment to draw the square.
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            return try RunLoopWait.run { try await ExclusionCheck.run() }
        }
        let percent = { (share: Double) in String(format: "%.2f%%", share * 100) }
        print("Magenta with every app:      \(percent(result.unfiltered)) of the screen")
        print("Magenta through the filter:  \(percent(result.filtered)) of the screen")
        guard result.unfiltered > 0 else {
            print("Inconclusive: the square did not show up even without the filter.")
            throw ExitCode.failure
        }
        guard result.filtered == 0 else {
            print("FAILED: the filter let the window through.")
            throw ExitCode.failure
        }
        print("Passed: the filter removed the window.")
    }

    @MainActor
    private static func showMagentaSquare() -> NSWindow {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 360, height: 360),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.level = .floating
        window.orderFrontRegardless()
        return window
    }
}
