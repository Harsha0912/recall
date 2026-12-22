import Foundation

let arguments = CommandLine.arguments
switch arguments[1] {
case "hour":
    try await hour(arguments[2], ticks: Int(arguments[3]) ?? 1_800, pace: Double(arguments[4]) ?? 0)
case "write":
    try keepSaving(
        URL(fileURLWithPath: arguments[2]),
        arguments[3],
        log: URL(fileURLWithPath: arguments[4])
    )
case "check":
    try compare(
        URL(fileURLWithPath: arguments[2]),
        log: URL(fileURLWithPath: arguments[3]),
        confirmed: Int(arguments[4]) ?? 0,
        name: arguments[5]
    )
default: exit(2)
}
