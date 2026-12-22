import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let words = Array(CommandLine.arguments.dropFirst())

guard ProcessInfo.processInfo.environment["PERF_CLOUD_MAC"] == "1", words.count > 0 else {
    print("Run this only on a cloud Mac.")
    exit(3)
}

switch words[0] {
case "encoder": Steps.encoder()
case "steps": try await Steps.run(width: Int(words[1])!, height: Int(words[2])!)
case "save": try Steps.save()
case "hour":
    try await Hours.run(
        Level(rawValue: words[1])!, Show(rawValue: words[2])!, displays: Int(words[3])!,
        seconds: Double(words[4])!
    )
default: exit(2)
}
