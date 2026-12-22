import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallScreen

enum GrowthRuns {
    static func size() -> Double {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "rss=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return 0 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n")
        where line.hasSuffix("/replayd") {
            return (Double(line.split(separator: " ")[0]) ?? 0) / 1_024
        }
        return 0
    }

    static func measure(_ name: String, done: Int, tally: Tally) async throws {
        try await Task.sleep(for: .seconds(2))
        _ = tally.take()
        let before = try ProcessTimes.read()
        let start = ContinuousClock.now
        try await Task.sleep(for: .seconds(12))
        let after = try ProcessTimes.read()
        let wall = (ContinuousClock.now - start) / .seconds(1)
        let moved = ProcessTimes.moved(from: before, to: after)
        let shown = ["replayd", "WindowServer", "SELF", "coreaudiod", "launchservicesd", "tccd"].map { process in
            "\(process) \(f((moved.first { $0.0 == process }?.1 ?? 0) / wall * 100, 2))"
        }
        let counts = tally.take().sorted { $0.key < $1.key }.map { "\($0.key)=\(f($0.value, 0))" }
        say("growth \(name) after \(done) at \(f(Date().timeIntervalSince(launched), 0))s: \(shown.joined(separator: " ")) replayd_MB \(f(size())) \(counts.joined(separator: " "))")
    }

    static func run(_ name: String, batches: [Int]) async throws {
        let limit = Double(ProcessInfo.processInfo.environment["PERF_BATCH_SECONDS"] ?? "") ?? 60
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("growth \(name): NOT ALLOWED") }
        let content = try await SCShareableContent.everything()
        guard let display = content.displays.first else { throw FrameSourceError.noDisplays }
        let tally = Tally()
        let sink = SoundSink(tally: tally)
        let sound = name.hasPrefix("sound")
        let whole = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let part = SCContentFilter(
            display: display, excludingApplications: Array(content.applications.prefix(1)), exceptingWindows: []
        )
        func open() async throws -> SCStream {
            let configuration = ScreenCaptureAudioSource.configuration
            if !sound {
                configuration.capturesAudio = false
                configuration.width = display.width
                configuration.height = display.height
            }
            let stream = SCStream(filter: whole, configuration: configuration, delegate: nil)
            let queue = DispatchQueue(label: "sink")
            if sound { try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: queue) }
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
            return stream
        }
        var stream = try await open()
        var done = 0
        try await measure(name, done: 0, tally: tally)
        for batch in batches {
            let end = ContinuousClock.now + .seconds(limit)
            for _ in 0..<batch where ContinuousClock.now < end {
                done += 1
                if name.hasSuffix("-filters") {
                    try await stream.updateContentFilter(done % 2 == 0 ? whole : part)
                } else if name.hasSuffix("-restarts") {
                    try await stream.stopCapture()
                    stream = try await open()
                } else if name.hasSuffix("-lists") {
                    _ = try await SCShareableContent.everything()
                } else if name.hasSuffix("-dropped") {
                    let next = try await open()
                    stream = next
                } else if name.hasSuffix("-waiting") {
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            try await measure(name, done: done, tally: tally)
        }
        try await stream.stopCapture()
        try await measure(name + "-closed", done: done, tally: tally)
        stream = try await open()
        try await measure(name + "-opened-again", done: done, tally: tally)
        try? await stream.stopCapture()
    }
}
