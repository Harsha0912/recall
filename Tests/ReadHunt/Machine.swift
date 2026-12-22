import Darwin
import Foundation

struct Machine {
    struct Entry {
        var name: String
        var cpu: Double
    }

    static func read() throws -> [Int32: Entry] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,time=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var found: [Int32: Entry] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), pid != task.processIdentifier else { continue }
            let seconds = parts[1].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            let name = URL(fileURLWithPath: String(parts[2])).lastPathComponent
            found[pid] = Entry(
                name: pid == getpid() ? "SELF" : name.replacingOccurrences(of: " ", with: "_"),
                cpu: seconds
            )
        }
        return found
    }

    static func moved(_ old: [Int32: Entry], _ new: [Int32: Entry], wall: Double) -> String {
        var sums: [String: Double] = [:]
        for (pid, entry) in new { sums[entry.name, default: 0] += entry.cpu - (old[pid]?.cpu ?? 0) }
        var apps = 0.0
        for (name, value) in sums where isRead(name) { apps += value }
        let server = sums["WindowServer"] ?? 0
        let busiest = sums.filter { $0.value > 0.05 }.sorted { $0.value > $1.value }.prefix(8)
        let top = busiest.map { item in "\(item.key)=\(f(item.value / wall * 100, 2))" }
        return "app_pct \(f(apps / wall * 100, 2)) window_server \(f(server / wall * 100, 2)) top "
            + top.joined(separator: " ")
    }

    static func isRead(_ name: String) -> Bool {
        name.hasPrefix("Stage") || name == "Safari" || name.hasPrefix("com.apple.WebKit")
    }
}
