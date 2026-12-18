import ArgumentParser
import Foundation
import RecallCore
import RecallKit

enum AppRequests {
    static func runningApp(in directory: URL, now: Date = Date()) -> AppStatus? {
        guard let status = try? AppStatusFile.read(in: directory), !status.isStale(now: now) else {
            return nil
        }
        return status
    }

    static func send(_ kind: AppRequest.Kind, dataDirectory: URL, now: Date = Date()) throws {
        _ = try RecordingControl(dataDirectory: dataDirectory).update {
            $0.request = AppRequest(kind: kind, requestedAt: now)
        }
    }

    static func setServer(
        enabled: Bool,
        dataDirectory: URL,
        now: Date = Date(),
        appIsRunning: Bool? = nil
    ) throws -> String {
        try ConfigFile.setServerEnabled(enabled, dataDirectory: dataDirectory)
        let word = enabled ? "on" : "off"
        let isRunning = appIsRunning ?? (runningApp(in: dataDirectory, now: now) != nil)
        guard isRunning else {
            return "Local server turned \(word) in config.json. "
                + "Recall.app is not running; it applies the setting when it starts."
        }
        try send(enabled ? .serverOn : .serverOff, dataDirectory: dataDirectory, now: now)
        return "Local server turned \(word). Recall.app is applying it now; "
            + "`recall status` shows the Local server line."
    }
}

struct QuitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quit",
        abstract: "Quit Recall.app, like Quit Recall in the menu."
    )

    @OptionGroup var data: DataOptions

    @Option(help: "Seconds to wait for the app to finish saving and exit.")
    var wait: Double = 20

    func run() throws {
        let sessions = closeSessions()
        guard let app = AppRequests.runningApp(in: data.directory) else {
            print("Recall.app is not running with this data folder.")
            if let sessions { report(sessions) }
            return
        }
        try AppRequests.send(.quit, dataDirectory: data.directory)
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if !AppStatus.processIsRunning(app.pid) {
                print("Recall.app (pid \(app.pid)) has quit.")
                if let sessions { report(sessions) }
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        print(
            "Asked Recall.app (pid \(app.pid)) to quit, but it is still running after "
                + "\(Int(wait)) seconds. It may still be saving; run `recall status` to check."
        )
        throw ExitCode.failure
    }

    private func closeSessions() -> Int? {
        guard FileManager.default.fileExists(atPath: data.directory.path) else { return nil }
        do {
            try RecallSessions.requestStop(.quit, hold: SessionStop.quitHold, in: data.directory)
        } catch {
            print("Could not ask assistant connections to close (\(error)).")
            return nil
        }
        return RecallSessions.live(in: data.directory).count
    }

    private func report(_ before: Int) {
        let drain = RecallSessions.waitForDrain(
            in: data.directory,
            timeout: min(wait, SessionStop.grace + 2)
        )
        if let line = SessionLines.drained(drain, before: before) { print(line) }
    }
}
