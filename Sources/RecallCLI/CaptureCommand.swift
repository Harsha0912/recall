import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallScreen

/// `recall capture --once` or `recall capture --interval 5`
///
/// Runs the same pipeline as the menu bar app, from a terminal. When you run
/// it from Terminal, macOS checks Terminal's Accessibility permission, not
/// Recall's. That makes it handy for testing before the app has permission.
struct CaptureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "capture",
        abstract: "Save what is on screen now, once or on a timer."
    )

    @OptionGroup var data: DataOptions

    @Flag(help: "Capture one moment and exit.")
    var once = false

    @Option(help: "Capture every this many seconds until you press Control-C.")
    var interval: Double?

    func validate() throws {
        if once == (interval != nil) {
            throw ValidationError("Pass either --once or --interval <seconds>.")
        }
        if let interval, !CaptureInterval.isValid(interval) {
            let minimum = UserSettings.minimumCaptureInterval
            throw ValidationError("--interval must be a number of seconds, at least \(minimum).")
        }
    }

    func run() throws {
        guard AccessibilityReader.isTrusted else {
            print(PermissionSteps.text)
            throw ExitCode.failure
        }
        let config = try ConfigFile.load(dataDirectory: data.directory)
        let pipeline = try CapturePipeline.live(config: config)

        guard let interval else {
            print(try pipeline.captureOnce().logLine)
            return
        }
        print("Capturing every \(interval) s into \(config.dataDirectory.path). Control-C stops.")
        while true {
            // One failed capture, such as a moment when the app holds the
            // database, should not end a long run. Report it and keep going.
            do {
                print(try pipeline.captureOnce().logLine)
            } catch {
                FileHandle.standardError.write(Data("capture failed: \(error)\n".utf8))
            }
            // When output goes to a file or a pipe, it is held back in big
            // chunks. Flushing shows each line right away.
            fflush(stdout)
            // Running the run loop, instead of sleeping, lets macOS deliver
            // "the front app changed" updates. Without it a long-running
            // command keeps seeing the app that was in front at launch.
            RunLoop.main.run(until: Date().addingTimeInterval(interval))
        }
    }
}
