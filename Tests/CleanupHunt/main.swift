import Darwin
import Foundation
import RecallCore
@testable import RecallKit
import RecallScreen
@testable import RecallStorage

setlinebuf(stdout)
let args = CommandLine.arguments, scene = args[1], length = Double(args[3])!
let dir = URL(fileURLWithPath: args[2]).appendingPathComponent("recall-hunt-data-\(scene)")
struct Keys: KeyStore {
    func readKey(named name: KeyName) throws -> Data? { Data((0..<32).map { UInt8($0) }) }
    func addKey(_ key: Data, named name: KeyName) throws -> Bool { false }
}
final class Screen: ScreenSnapshotProvider, @unchecked Sendable {
    let began = Date()
    func snapshot() throws -> ScreenSnapshot? {
        let n = scene == "still" ? 0 : Int(Date().timeIntervalSince(began) / 5)
        return ScreenSnapshot(appName: "Made Up", bundleID: scene == "excluded" ? "test.bank" : "test.app", windowTitle: "screen \(n)", text: (0..<40).map { "word\($0 * 7 + n * 31)" }.joined(separator: " "), capturedAt: Date())
    }
}
let began = ContinuousClock.now
func say(_ line: String) { print("\(scene) at \(String(format: "%.0f", (ContinuousClock.now - began) / .seconds(1))) s: \(line)") }
func cpu() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000
}
let watch = QuietWatch(isAway: { false }) { say($0.map { "NOTICE \($0.part)" } ?? "cleared") }
let started = cpu()
if scene == "cost" || scene == "costoff" {
    if scene == "cost" { watch.use(limits: .init(), pictures: { 1 }); watch.start() }
    Thread.sleep(forTimeInterval: length)
    say("CPU \(String(format: "%.2f", (cpu() - started) * 1000)) ms in \(Int(length)) s")
    exit(0)
}
let database = try RecallDatabase.open(in: dir, keyStore: Keys())
let source = ScreenTextSource(
    pipeline: CapturePipeline(provider: Screen(), store: database.moments, exclusions: ExclusionList(bundleIDs: ["test.bank"], hosts: [], privateWindowMarkers: [])),
    interval: 2,
    isTrusted: { scene != "untrusted" },
    secondsSinceInput: { scene == "still" ? 600 : 0 },
    onReport: { watch.reported($0) }
)
await source.apply(RecordingState(paused: scene == "paused"))
watch.use(limits: .standard(captureInterval: 2), pictures: nil)
watch.expect(.init(text: true))
watch.start()
try await source.start()
say("started")
switch scene {
case "locked":
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 20)
        try? database.inTransaction { say("database held"); Thread.sleep(forTimeInterval: 100); say("database free") }
    }
case "threads":
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 20)
        say("every shared thread taken")
        for _ in 0..<64 { Task.detached(priority: .userInitiated) { Thread.sleep(forTimeInterval: 8) } }
        for _ in 0..<64 { Task.detached { Thread.sleep(forTimeInterval: 8) } }
        for _ in 0..<64 { Task.detached(priority: .utility) { Thread.sleep(forTimeInterval: 8) } }
    }
case "busy":
    for _ in 0..<(4 * ProcessInfo.processInfo.activeProcessorCount) {
        Thread.detachNewThread { var x = 1.0; while true { x = (x * 1.000001).truncatingRemainder(dividingBy: 10) } }
    }
default: break
}
Thread.detachNewThread {
    Thread.sleep(forTimeInterval: length)
    say("CPU \(String(format: "%.0f", (cpu() - started) * 1000)) ms, moments \((try? database.moments.count()) ?? -1), done")
    exit(0)
}
while true { try await Task.sleep(for: .seconds(3600)) }
