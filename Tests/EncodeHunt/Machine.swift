import Darwin
import Foundation

struct Machine {
    struct Entry {
        var name: String
        var cpu: Double
        var memory: Double
    }

    static func read() throws -> [Int32: Entry] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,time=,rss=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var found: [Int32: Entry] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), pid != task.processIdentifier else { continue }
            let seconds = parts[1].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            let name = URL(fileURLWithPath: String(parts[3])).lastPathComponent
            found[pid] = Entry(
                name: pid == getpid() ? "SELF" : name.replacingOccurrences(of: " ", with: "_"),
                cpu: seconds,
                memory: (Double(parts[2]) ?? 0) / 1_024
            )
        }
        return found
    }

    static func isVideo(_ name: String) -> Bool {
        ["VTEncoder", "VTDecoder", "videocodecd", "mediaserverd", "coremedia"].contains {
            name.lowercased().contains($0.lowercased())
        }
    }

    static func moved(_ old: [Int32: Entry], _ new: [Int32: Entry], wall: Double) -> String {
        var sums: [String: Double] = [:]
        for (pid, entry) in new { sums[entry.name, default: 0] += entry.cpu - (old[pid]?.cpu ?? 0) }
        let video = new.filter { isVideo($0.value.name) }
        var videoCPU: Double = 0
        var memory: [String] = []
        for (pid, entry) in video {
            videoCPU += entry.cpu - (old[pid]?.cpu ?? 0)
            let usage = Usage.of(pid)
            let sizes: [String] = [
                "rss=\(f(entry.memory))", "footprint=\(f(usage.footprint))",
                "peak=\(f(usage.lifetimePeak))", "disk=\(f(usage.diskWrites))",
            ]
            memory.append("\(entry.name)#\(pid):" + sizes.joined(separator: ","))
        }
        let busiest = sums.filter { $0.value > 0.05 }.sorted { $0.value > $1.value }.prefix(8)
        let top = busiest.map { item in "\(item.key)=\(f(item.value / wall * 100, 2))" }
        let held = memory.sorted().joined(separator: " ")
        let percent = f(videoCPU / wall * 100, 3)
        return "encoder_pct \(percent) encoder_mem [\(held)] top \(top.joined(separator: " "))"
    }
}
