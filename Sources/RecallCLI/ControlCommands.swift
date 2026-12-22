import ArgumentParser
import Foundation
import RecallCore
import RecallKit

struct PauseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Stop recording until you run recall resume."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let state: RecordingState
        do {
            state = try RecordingControl(dataDirectory: data.directory).update { $0.paused = true }
        } catch {
            throw PauseNotSaved(cause: error)
        }
        print(ControlLine.lines(in: data.directory, state: state).joined(separator: "\n"))
    }
}

struct PauseNotSaved: Error, CustomStringConvertible {
    let cause: any Error

    var description: String {
        guard let error = cause as? RecordingControlError else {
            return "Could not pause Recall, so it may still be recording. "
                + cause.localizedDescription
        }
        guard error.isUnsavedChange else { return "Could not save the pause. \(error)" }
        return "Could not pause Recall, so it may still be recording. \(error)"
    }
}

struct ResumeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resume",
        abstract: "Start recording again after recall pause."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let state = try RecordingControl(dataDirectory: data.directory).update { $0.paused = false }
        print(ControlLine.lines(in: data.directory, state: state).joined(separator: "\n"))
    }
}

struct CallModeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "call-mode",
        abstract: "Turn system audio recording on or off (off by default)."
    )

    enum Setting: String, ExpressibleByArgument, CaseIterable {
        case on, off
    }

    @OptionGroup var data: DataOptions

    @Argument(help: "on or off.")
    var setting: Setting

    func run() throws {
        let control = RecordingControl(dataDirectory: data.directory)
        let state = try control.update { $0.callMode = setting == .on }
        print(ControlLine.lines(in: data.directory, state: state).joined(separator: "\n"))
    }
}
