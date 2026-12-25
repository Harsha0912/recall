import Foundation

@main
struct Waits {
    static func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    static func main() async throws {
        let way = CommandLine.arguments.dropFirst().first ?? "plain"
        var activity: (any NSObjectProtocol)?
        if way == "critical" {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .latencyCritical,
                reason: "Measure short waits"
            )
        }
        let clock = ContinuousClock()
        for wanted in [5, 10, 20, 25, 50] {
            var taken: [Double] = []
            for _ in 0..<8 {
                let began = clock.now
                if way == "exact" {
                    try await Task.sleep(for: .milliseconds(wanted), tolerance: Duration.zero)
                } else {
                    try await Task.sleep(for: .milliseconds(wanted))
                }
                taken.append((clock.now - began) / Duration.milliseconds(1))
            }
            taken.sort()
            let middle = String(format: "%.1f", taken[4])
            let most = String(format: "%.1f", taken[7])
            say("\(wanted) ms took \(middle) ms in the middle, \(most) ms at most")
        }
        say("done")
        _ = try FileHandle.standardInput.readToEnd()
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
        }
    }
}
