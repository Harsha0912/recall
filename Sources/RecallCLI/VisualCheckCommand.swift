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
        guard outcome == .passed else { throw ExitCode.failure }
    }
}

struct ExclusionCheckRun: Sendable {
    enum Outcome: Equatable, Sendable {
        case passed
        case noPermission
        case inconclusive
        case leaked
    }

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
        let percent = { (share: Double) in String(format: "%.2f%%", share * 100) }
        write("Magenta inside the check's window:")
        write("  every app:                          \(percent(result.unfiltered))")
        write("  filter leaving out this process:    \(percent(result.withoutProcess))")
        write("  filter leaving out a private title: \(percent(result.withoutWindow))")
        write("Magenta elsewhere on the screen:      \(percent(result.elsewhere)) (not counted)")
        guard result.unfiltered >= coveredEnough else {
            write("Inconclusive: the window was not fully drawn even without the filter.")
            return .inconclusive
        }
        guard result.withoutProcess == 0 else {
            write("FAILED: the filter let a window of a left-out process through.")
            return .leaked
        }
        guard result.withoutWindow == 0 else {
            write("FAILED: the filter let a window with a private title through.")
            return .leaked
        }
        write("Passed: the filter removed the window both ways.")
        return .passed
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
