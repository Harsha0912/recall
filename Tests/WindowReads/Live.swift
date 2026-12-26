import AppKit
import Foundation
import RecallScreen

enum Live {
    @MainActor
    static func stageIsInFront() -> Bool {
        CFRunLoopRunInMode(.defaultMode, 0.02, false)
        return NSWorkspace.shared.frontmostApplication?.executableURL?.lastPathComponent
            == "StageApp"
    }

    static func appSeconds() throws -> Double {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "time=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var total = 0.0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1].hasSuffix("/StageApp") else { continue }
            total += parts[0].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        }
        return total
    }

    static func run(reads: Int) async throws {
        guard AccessibilityReader.isTrusted else { return say("live NOT ALLOWED") }
        let reader = AccessibilityReader()
        for _ in 0..<40 where await !stageIsInFront() {
            try await Task.sleep(for: .milliseconds(250))
        }
        guard await stageIsInFront() else { return say("live NOT IN FRONT") }
        try await Task.sleep(for: .seconds(3))
        let theirs = try appSeconds()
        let own = Usage.of().cpu
        let begin = ContinuousClock.now
        var each: [Double] = []
        var characters = 0
        var apps: Set<String> = []
        for turn in 1...reads {
            guard await stageIsInFront() else { return say("live NOT IN FRONT") }
            let start = ContinuousClock.now
            let snapshot = try reader.snapshot()
            each.append((ContinuousClock.now - start) / .milliseconds(1))
            characters = snapshot?.text.count ?? -1
            apps.insert(snapshot?.appName ?? "none")
            try await Task.sleep(until: begin + .seconds(turn), clock: .continuous)
        }
        let mine = (Usage.of().cpu - own) * 1_000 / Double(reads)
        let spent = (try appSeconds() - theirs) * 1_000 / Double(reads)
        let middle = each.sorted()[each.count / 2]
        say(
            "live app_ms \(f(spent, 2)) own_ms \(f(mine, 2)) clock_ms \(f(middle, 2)) "
                + "characters \(characters) apps \(apps.sorted().joined(separator: ","))"
        )
    }
}
