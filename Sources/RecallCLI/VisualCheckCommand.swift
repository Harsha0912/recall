import AppKit
import ArgumentParser
import RecallScreen

struct VisualCheckExclusionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "check-exclusion",
        abstract: "Check on the real screen that the capture filter removes a window."
    )

    func run() async throws {
        let outcome = try await ExclusionCheckRun.live.run { print($0) }
        switch outcome {
        case .passed: return
        case .leaked: throw ExitCode(ExclusionCheckRun.leakExitCode)
        case .noPermission, .inconclusive: throw ExitCode.failure
        }
    }
}

struct ExclusionCheckRun: Sendable {
    enum Outcome: Equatable, Sendable {
        case passed
        case noPermission
        case inconclusive
        case leaked
    }

    static let leakExitCode: Int32 = 2

    var hasPermission: @Sendable () -> Bool
    var showWindow: @MainActor @Sendable () -> @MainActor () -> Void
    var measure: @Sendable () async throws -> ExclusionCheck.Result
    var drawDelay: TimeInterval

    static let live = ExclusionCheckRun(
        hasPermission: { CGPreflightScreenCaptureAccess() },
        showWindow: { MagentaSquare.show() },
        measure: { try await ExclusionCheck.run() },
        drawDelay: 1
    )

    static let coveredEnough = 0.9

    @MainActor
    func run(write: (String) -> Void) throws -> Outcome {
        guard hasPermission() else {
            write("This needs the Screen Recording permission for the app running it.")
            return .noPermission
        }
        let close = showWindow()
        defer { close() }
        RunLoop.main.run(until: Date().addingTimeInterval(drawDelay))
        let result = try RunLoopWait.run(measure)
        return Self.report(result, write: write)
    }

    static func report(_ result: ExclusionCheck.Result, write: (String) -> Void) -> Outcome {
        guard result.foundWindow else {
            write("Inconclusive: the check's own window is not on screen in the window list.")
            return .inconclusive
        }
        describeOwner(result, write: write)
        let percent = { (share: Double) in String(format: "%7.2f%%", share * 100) }
        write("Magenta inside the check's window:")
        for shot in result.shots {
            var line = "  \(label(shot.route).padding(toLength: 46, withPad: " ", startingAt: 0))"
            line += "\(percent(shot.inside))  (\(shot.includedApps) apps included, "
            line += "\(shot.exceptedWindows) windows excepted"
            line += shot.sameBundleIncluded ? ", a process with the same bundle ID included)" : ")"
            write(line)
        }
        write("Magenta elsewhere on the screen: \(percent(result.elsewhere)) (not counted)")
        guard let unfiltered = result.share(.everyApp), unfiltered >= coveredEnough else {
            write("Inconclusive: the window was not fully drawn even without the filter.")
            return .inconclusive
        }
        if let excluded = result.share(.excludedApp), excluded > 0 {
            write(
                "LEAK: a window of an app on the exclusion list reached the picture. "
                    + "Excluded apps are not safe from the video on this Mac."
            )
            return .leaked
        }
        if let window = result.share(.windowID), window > 0 {
            write(
                "LEAK: a window left out by its window ID reached the picture. "
                    + "Private and blocked windows are not safe from the video on this Mac."
            )
            return .leaked
        }
        guard result.share(.excludedApp) != nil else {
            write(
                "Inconclusive: ScreenCaptureKit gave the check's window no bundle ID, "
                    + "so the excluded-app route could not be measured. Run it from Recall.app."
            )
            return .inconclusive
        }
        notes(result, write: write)
        write("Passed: both routes that decide the result removed the window.")
        write(
            "This proves the filter removes a window it has chosen to leave out. It does not prove "
                + "that Recall recognises a real private browser window: that choice reads the "
                + "browser's Accessibility title, which this check's own window does not have."
        )
        return .passed
    }

    static func label(_ route: ExclusionCheck.Route) -> String {
        switch route {
        case .everyApp: "every app:"
        case .excludedApp: "app left out by bundle ID (decides):"
        case .windowID: "window left out by ID (decides):"
        case .ownProcessOnly: "diagnostic, own process ID only:"
        case .excludedAppAndWindow: "diagnostic, app left out and window excepted:"
        }
    }

    private static func describeOwner(_ result: ExclusionCheck.Result, write: (String) -> Void) {
        let bundle = result.ownerBundleID.isEmpty ? "none" : result.ownerBundleID
        write("This process: pid \(result.ownProcessID)")
        write(
            "Its window's owner as ScreenCaptureKit reports it: pid \(result.ownerProcessID), "
                + "bundle ID \(bundle)"
        )
        let others = result.sameBundleProcessIDs
        let pids = others.map(String.init).joined(separator: ", ")
        write(
            others.isEmpty
                ? "Other processes with that bundle ID: none"
                : "Other processes with that bundle ID: \(others.count) (pid \(pids))"
        )
    }

    private static func notes(_ result: ExclusionCheck.Result, write: (String) -> Void) {
        if let own = result.share(.ownProcessOnly), own > 0 {
            write(
                "Note: leaving out only this process ID did not remove the window. "
                    + "Recall does not rely on that route; it leaves out every process "
                    + "with its own bundle ID."
            )
        }
        if let doubled = result.share(.excludedAppAndWindow), doubled > 0 {
            write(
                "Note: also listing the left-out app's window in exceptingWindows put it back "
                    + "in the picture, as Apple's header describes. Recall does not list those windows."
            )
        }
    }
}

enum MagentaSquare {
    @MainActor
    static func show() -> @MainActor () -> Void {
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 360, height: 360),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = ExclusionCheck.windowTitle
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.level = .floating
        window.orderFrontRegardless()
        return { window.close() }
    }
}
