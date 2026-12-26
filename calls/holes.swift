import AppKit
import AudioToolbox
import CoreMedia
import Foundation
import ScreenCaptureKit

setbuf(stdout, nil)
let args = CommandLine.arguments
let rate = 48_000.0
let low = 300.0, slope = 200.0, turn = 10.0

struct Hole { let start: Int, end: Int }

func holes(_ sound: [Float]) -> [Hole] {
    var peaks: [Float] = []
    var at = 0
    while at + 4_800 <= sound.count {
        peaks.append(sound[at..<(at + 4_800)].reduce(0) { max($0, abs($1)) })
        at += 4_800
    }
    let limit = (peaks.isEmpty ? 0 : peaks.sorted()[peaks.count / 2]) * 0.02
    guard limit > 0 else { return [] }
    var found: [Hole] = [], start: Int?
    for (index, value) in sound.enumerated() {
        if abs(value) <= limit {
            if start == nil { start = index }
        } else if let begun = start {
            if index - begun >= 96 { found.append(Hole(start: begun, end: index)) }
            start = nil
        }
    }
    if let begun = start, sound.count - begun >= 96 { found.append(Hole(start: begun, end: sound.count)) }
    return found
}

func place(_ sound: [Float], _ range: Range<Int>) -> Double? {
    guard range.lowerBound > 0, range.upperBound <= sound.count else { return nil }
    var first: Double?, last = 0.0, waves = -1
    for index in (range.lowerBound + 1)..<range.upperBound where sound[index - 1] < 0 && sound[index] >= 0 {
        let before = Double(sound[index - 1]), after = Double(sound[index])
        last = Double(index - 1) + before / (before - after)
        if first == nil { first = last }
        waves += 1
    }
    guard let first, waves > 8 else { return nil }
    let pitch = Double(waves) / (last - first) * rate
    let position = (pitch - low) / slope
    guard position > 0.1, position < turn - 0.1 else { return nil }
    let offset = position - (first + last) / 2 / rate
    return offset - (offset / turn).rounded(.down) * turn
}

func shift(_ from: Double, _ to: Double) -> Double {
    let raw = to - from
    return raw - (raw / turn).rounded() * turn
}

func report(_ name: String, _ sound: [Float], _ jumps: [(Double, Double)]) {
    let seconds = Double(sound.count) / rate
    let found = holes(sound)
    let silent = found.reduce(0) { $0 + $1.end - $1.start }
    print(String(format: "HOLES %@ | seconds %.1f | peak %.4f | holes %d | silent in all %.3f s | jumps in macOS's own times %d", name, seconds, sound.reduce(0) { max($0, abs($1)) }, found.count, Double(silent) / rate, jumps.count))
    let window = 4_096
    for hole in found.prefix(60) {
        let before = place(sound, (hole.start - window - 240)..<(hole.start - 240)), after = place(sound, (hole.end + 240)..<(hole.end + 240 + window))
        let moved = before.flatMap { one in after.map { String(format: "%+.4f s", shift(one, $0)) } } ?? "unknown"
        print(String(format: "HOLE %@ | at %.3f s | long %.4f s | the sound afterwards is ahead by %@", name, Double(hole.start) / rate, Double(hole.end - hole.start) / rate, moved))
    }
    var line: [String] = []
    var last: Double?
    for second in stride(from: 0.5, to: seconds - 0.2, by: 0.25) {
        let from = Int(second * rate), range = from..<(from + window)
        if found.contains(where: { $0.start < range.upperBound && $0.end > range.lowerBound }) { continue }
        guard let now = place(sound, range) else { continue }
        if let last, abs(shift(last, now)) > 0.002 { line.append(String(format: "%.2f s %+.4f", second, shift(last, now))) }
        last = now
    }
    print("PLACE \(name) | steps bigger than 2 ms: \(line.isEmpty ? "none" : line.prefix(80).joined(separator: ", "))")
    for jump in jumps.prefix(20) { print(String(format: "TIME %@ | at %.3f s macOS's time jumps by %+.4f s", name, jump.0, jump.1)) }
}

final class Heard: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var sound: [Float] = [], jumps: [(Double, Double)] = [], next: Double?

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        try? sample.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
            let time = sample.presentationTimeStamp.seconds
            lock.withLock {
                if let next, abs(time - next) > 0.001 { jumps.append((Double(sound.count) / rate, time - next)) }
                sound.append(contentsOf: values)
                next = time + Double(values.count) / rate
            }
        }
    }

    var all: ([Float], [(Double, Double)]) { lock.withLock { (sound, jumps) } }
}

func listen(_ filter: SCContentFilter, _ heard: Heard) async throws -> SCStream {
    let setup = SCStreamConfiguration()
    setup.capturesAudio = true
    setup.excludesCurrentProcessAudio = false
    setup.sampleRate = Int(rate)
    setup.channelCount = 1
    setup.width = 2
    setup.height = 2
    setup.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    let stream = SCStream(filter: filter, configuration: setup, delegate: nil)
    try stream.addStreamOutput(heard, type: .audio, sampleHandlerQueue: DispatchQueue(label: "heard"))
    try await stream.startCapture()
    return stream
}

func measure(_ pid: Int32, _ seconds: Double, beside: Bool, silent: Int32) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first, let app = content.applications.first(where: { $0.processID == pid }) else {
        print("HOLES the app isn't in macOS's list")
        return
    }
    guard let other = content.applications.first(where: { $0.processID == silent }) else {
        print("HOLES the silent test app isn't in macOS's list")
        return
    }
    print("LISTED \(app.bundleIdentifier) and \(other.bundleIdentifier)")
    let ways = [("all apps but the silent test app", SCContentFilter(display: display, excludingApplications: [other], exceptingWindows: []))]
    for (name, filter) in ways {
        let alone = Heard(), whole = Heard()
        var streams = [try await listen(filter, alone)]
        if beside { streams.append(try await listen(SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []), whole)) }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        for stream in streams { try? await stream.stopCapture() }
        report(name, alone.all.0, alone.all.1)
        if beside { report("whole Mac beside \(name)", whole.all.0, whole.all.1) }
    }
}

func tone(_ seconds: Double, from start: Double = 0) -> [Float] {
    (0..<Int(seconds * rate)).map { index in
        let time = (start + Double(index) / rate).truncatingRemainder(dividingBy: turn)
        return Float(0.3 * sin(2 * Double.pi * (low * time + slope * time * time / 2)))
    }
}

switch args.count > 1 ? args[1] : "" {
case "check":
    let clean = tone(30)
    report("clean", clean, [])
    var muted = clean
    for index in Int(5 * rate)..<Int(5.12 * rate) { muted[index] = 0 }
    report("muted for 0.12 s", muted, [])
    let silence = [Float](repeating: 0, count: Int(0.12 * rate))
    report("held up for 0.12 s", Array(clean[..<Int(5 * rate)]) + silence + Array(clean[Int(5 * rate)...]), [])
    report("silent for 0.12 s, then 0.3 s further", Array(clean[..<Int(5 * rate)]) + silence + Array(clean[Int(5.3 * rate)...]), [])
    report("0.05 s cut out without silence", Array(clean[..<Int(7 * rate)]) + Array(clean[Int(7.05 * rate)...]), [])
case "tone":
    let sound = tone(turn)
    var file = Data()
    func add<T>(_ value: T) { withUnsafeBytes(of: value) { file.append(contentsOf: $0) } }
    let size = UInt32(sound.count * 2)
    file.append(contentsOf: Array("RIFF".utf8)); add(size + 36); file.append(contentsOf: Array("WAVEfmt ".utf8))
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate) * 2); add(UInt16(2)); add(UInt16(16))
    file.append(contentsOf: Array("data".utf8)); add(size)
    for value in sound { add(Int16(value * 32_767)) }
    try file.write(to: URL(fileURLWithPath: args[2]))
case "sit":
    DispatchQueue.main.asyncAfter(deadline: .now() + 600) { exit(0) }
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 320, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Silent test app"
        window.orderFront(nil)
        withExtendedLifetime(window) { app.run() }
    }
case "measure":
    let environment = ProcessInfo.processInfo.environment
    guard environment["RECALL_CLOUD_JOB"] == "1", environment["GITHUB_ACTIONS"] == "true", environment["RUNNER_ENVIRONMENT"] == "github-hosted", args.count == 6, let silent = Int32(args[5]), let pid = Int32(args[2]), let seconds = Double(args[3]) else {
        print("Only for GitHub's Macs.")
        exit(3)
    }
    _ = CGMainDisplayID()
    Task.detached {
        do { try await measure(pid, seconds, beside: args[4] == "beside", silent: silent) } catch { print("HOLES failed \(error.localizedDescription)") }
        exit(0)
    }
    RunLoop.main.run()
default: exit(2)
}
