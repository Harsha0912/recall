import Foundation
import RecallStorage

@MainActor
enum QuietTrial {
    static let started = Date()
    static var last = ""

    static func say(_ text: String) {
        FileHandle.standardOutput.write(
            Data("TRIAL \(Int(Date().timeIntervalSince(started))) s: \(text)\n".utf8)
        )
    }

    static func note(_ state: MenuState) {
        let lines = MenuModel.entries(for: state).prefix(4).map { String(describing: $0) }
        let icon = StatusIconModel(state: state)
        let text = "menu \(state.menuStatus) | \(state.menuWarning?.title ?? "no warning") | icon \(icon.glyph) \(icon.tooltip)"
        guard text != last else { return }
        last = text
        say(text + " | " + String(lines.count))
    }

    static func begin(_ database: RecallDatabase) {
        say("sources started")
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 60)
            Task { @MainActor in say("database held") }
            try? database.inTransaction { Thread.sleep(forTimeInterval: 100) }
            Task { @MainActor in say("database free") }
            Thread.sleep(forTimeInterval: 60)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    say("main thread frozen")
                    Thread.sleep(forTimeInterval: 150)
                    say("main thread back")
                }
            }
        }
    }
}
