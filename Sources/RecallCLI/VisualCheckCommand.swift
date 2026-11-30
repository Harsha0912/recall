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

struct ExclusionShares: Equatable, Sendable {
    var unfiltered: Double
    var filtered: Double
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
    var measure: @Sendable () async throws -> ExclusionShares
    var drawDelay: TimeInterval

    static let live = ExclusionCheckRun(
        hasPermission: { CGPreflightScreenCaptureAccess() },
        showWindow: { MagentaSquare.show() },
        measure: {
            let result = try await ExclusionCheck.run()
            return ExclusionShares(unfiltered: result.unfiltered, filtered: result.filtered)
        },
        drawDelay: 1
    )

    @MainActor
    func run(write: (String) -> Void) throws -> Outcome {
        guard hasPermission() else {
            write("This needs the Screen Recording permission for the app running it.")
            return .noPermission
        }
        let close = showWindow()
        defer { close() }
        RunLoop.main.run(until: Date().addingTimeInterval(drawDelay))
        let shares = try RunLoopWait.run(measure)
        return Self.report(shares, write: write)
    }

    static func report(_ shares: ExclusionShares, write: (String) -> Void) -> Outcome {
        let percent = { (share: Double) in String(format: "%.2f%%", share * 100) }
        write("Magenta with every app:      \(percent(shares.unfiltered)) of the screen")
        write("Magenta through the filter:  \(percent(shares.filtered)) of the screen")
        guard shares.unfiltered > 0 else {
            write("Inconclusive: the square did not show up even without the filter.")
            return .inconclusive
        }
        guard shares.filtered == 0 else {
            write("FAILED: the filter let the window through.")
            return .leaked
        }
        write("Passed: the filter removed the window.")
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
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        window.level = .floating
        window.orderFrontRegardless()
        return { window.close() }
    }
}
