import ArgumentParser
import Foundation
import RecallCore
import RecallKit

/// `recall pause`: every recorder stops until `recall resume`.
struct PauseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Stop recording until you run recall resume."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let state = try RecordingControl(dataDirectory: data.directory).update { $0.paused = true }
        print(ControlLine.text(for: state))
    }
}

/// `recall resume`: recording starts again.
struct ResumeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resume",
        abstract: "Start recording again after recall pause."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        let state = try RecordingControl(dataDirectory: data.directory).update { $0.paused = false }
        print(ControlLine.text(for: state))
    }
}

/// `recall call-mode on` records system audio (the other side of a call)
/// as well as the microphone. `off` stops system audio.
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
        print(ControlLine.text(for: state))
    }
}

/// The switches as one line, shared by these commands and `recall status`.
enum ControlLine {
    static func text(for state: RecordingState) -> String {
        [
            state.paused ? "paused" : "recording",
            "call mode \(state.callMode ? "on" : "off")",
            "visual record \(state.visualRecordEnabled ? "on" : "off")",
        ].joined(separator: ", ")
    }
}
