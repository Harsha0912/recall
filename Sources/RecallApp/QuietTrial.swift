import Foundation
import RecallCore
import RecallKit
import RecallStorage

@MainActor
enum QuietTrial {
    static let started = Date()
    static var last = ""
    static var latest = MenuState()

    static func say(_ text: String) {
        let line = "TRIAL \(Int(Date().timeIntervalSince(started))) s: \(text)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    static func note(_ state: MenuState) {
        latest = state
        let icon = StatusIconModel(state: state)
        let notice = state.shownQuietStop.map { "NOTICE \($0.part)" } ?? "no notice"
        let text = "\(notice) | menu \(state.menuStatus) | icon \(icon.glyph)"
        guard text != last else { return }
        last = text
        say(text)
    }

    static func beat() {
        let lines = latest.sourceLines.filter {
            $0.hasPrefix("Screen text:") || $0.hasPrefix("Visual record:")
                || $0.hasPrefix("  frames:")
        }.map { String($0.prefix(75)) }
        let stop = latest.quietStop.map { "\($0.part)" } ?? "none"
        say("beat stop \(stop) | \(latest.phase) | " + lines.joined(separator: " / "))
    }

    static func begin(_ delegate: AppDelegate, _ database: RecallDatabase) {
        guard let path = ProcessInfo.processInfo.environment["QUIET_COMMANDS"] else { return }
        say("sources started")
        Thread.detachNewThread {
            var ticks = 0
            while true {
                Thread.sleep(forTimeInterval: 1)
                ticks += 1
                if ticks % 60 == 0 { DispatchQueue.main.async { MainActor.assumeIsolated { beat() } } }
                guard let word = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(atPath: path)
                let command = word.trimmingCharacters(in: .whitespacesAndNewlines)
                if command == "hold" {
                    Thread.detachNewThread {
                        DispatchQueue.main.async { MainActor.assumeIsolated { say("database held") } }
                        try? database.inTransaction { Thread.sleep(forTimeInterval: 100) }
                        DispatchQueue.main.async { MainActor.assumeIsolated { say("database free") } }
                    }
                    continue
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        say("COMMAND \(command)")
                        switch command {
                        case "pause": delegate.perform(.pause)
                        case "resume": delegate.perform(.resume)
                        case "lock", "unlock":
                            _ = try? delegate.controller.control.update {
                                $0.simulation = SimulationRequest(event: command, requestedAt: Date())
                            }
                        default: break
                        }
                    }
                }
            }
        }
    }
}
