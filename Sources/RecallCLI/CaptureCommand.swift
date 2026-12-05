import ArgumentParser
import Foundation
import RecallCore
import RecallKit
import RecallScreen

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
            print(describe(try pipeline.captureOnce()))
            return
        }
        print("Capturing every \(interval) s into \(config.dataDirectory.path). Control-C stops.")
        while true {
            do {
                print(describe(try pipeline.captureOnce()))
            } catch {
                FileHandle.standardError.write(Data("capture failed: \(error)\n".utf8))
            }
            fflush(stdout)
            RunLoop.main.run(until: Date().addingTimeInterval(interval))
        }
    }

    private func describe(_ outcome: CaptureOutcome) -> String {
        switch outcome {
        case .saved(let moment):
            let size = "\(moment.text.count) characters"
            return "saved: \(moment.appName) | \(moment.windowTitle) (\(size))"
        case .updated(let moment):
            let size = "\(moment.text.count) characters"
            return "updated: \(moment.appName) | \(moment.windowTitle) (\(size))"
        case .excluded(let reason):
            return "skipped: \(reason)"
        case .unchanged:
            return "unchanged"
        case .nothingOnScreen:
            return "nothing to read"
        }
    }
}
