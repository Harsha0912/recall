import AppKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let words = Array(CommandLine.arguments.dropFirst())

guard ProcessInfo.processInfo.environment["WINDOW_READS_CLOUD_MAC"] == "1", let first = words.first
else {
    print("This opens a window and reads it. Run it only on a cloud Mac.")
    exit(3)
}

switch first {
case "compare":
    let kind = words.count > 1 ? words[1] : ""
    guard Compare.kinds.contains(kind) else { exit(2) }
    try Compare.run(kind, extraWork: words.last == "slower" ? 0.1 : 0)
case "stage":
    Stage.run("document", "typing", log: words[1], turn: -1)
case "live":
    _ = NSApplication.shared
    try await Live.run(reads: 30)
default: exit(2)
}
