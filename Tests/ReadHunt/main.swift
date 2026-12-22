import AppKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let words = Array(CommandLine.arguments.dropFirst())

guard ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] == "1", words.count > 1 else {
    print("This opens windows and reads them. Run it only on a cloud Mac.")
    exit(3)
}

switch words[0] {
case "stage":
    Stage.run(words[1], words[2], log: words[3], turn: words.count > 4 ? Int(words[4]) ?? -1 : -1)
case "anatomy":
    _ = NSApplication.shared
    try await Task.sleep(for: .seconds(1))
    try Reads.anatomy(words[1])
case "parts":
    for kind in Parts.kinds { try Parts.run(kind) }
case "rules":
    Rules.run()
case "compare":
    for kind in Compare.kinds { try Compare.run(kind) }
case "loop":
    try Parts.loop(words[1], seconds: 40)
case "rush":
    _ = NSApplication.shared
    try await Task.sleep(for: .seconds(1))
    try await Rush.run(words[1], seconds: 40)
case "ways":
    _ = NSApplication.shared
    try await Task.sleep(for: .seconds(1))
    WebWays.pressEnd()
    try await Task.sleep(for: .seconds(2))
    try WebWays.run(words[1])
case "proof":
    _ = NSApplication.shared
    try await Task.sleep(for: .seconds(1))
    try Proof.run(words[1])
case "read":
    _ = NSApplication.shared
    try await Reads.run(
        words[1], words[2], seconds: Double(words[3]) ?? 40, idle: words[4] == "idle", log: words[5]
    )
default: exit(2)
}
