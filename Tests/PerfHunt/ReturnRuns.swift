import AVFoundation
import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

@MainActor
enum MarkerApp {
    static func run(tone: Double, magenta: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screen = NSScreen.screens.max { $0.frame.width < $1.frame.width }?.frame ?? .zero
        let half = screen.width / 2 - 40
        let place = NSRect(
            x: screen.minX + (magenta ? 20 : screen.width / 2 + 20), y: screen.minY + 80,
            width: half, height: screen.height - 200
        )
        let window = NSWindow(
            contentRect: place, styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.title = magenta ? "Left out" : "Kept"
        window.backgroundColor = magenta ? NSColor(red: 1, green: 0, blue: 1, alpha: 1)
            : NSColor(red: 0, green: 1, blue: 0, alpha: 1)
        window.orderFrontRegardless()
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
        nonisolated(unsafe) var phase = 0.0
        let step = 2 * Double.pi * tone / 48_000
        let source = AVAudioSourceNode { _, _, count, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for index in 0..<Int(count) {
                let value = Float(sin(phase) * 0.3)
                phase += step
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[index] = value
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            say("marker \(window.title) tone \(tone) playing \(engine.isRunning)")
        } catch {
            say("marker \(window.title) tone \(tone) failed \(error)")
        }
        nonisolated(unsafe) let playing = engine
        nonisolated(unsafe) var rendered = 0.0
        let opened = Date()
        let changes = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { _ in
            say("marker \(Int(tone)) \(Date().ISO8601Format()) configuration changed, running \(playing.isRunning)")
        }
        let look = Timer(timeInterval: 10, repeats: true) { _ in
            let moved = phase - rendered
            rendered = phase
            say("marker \(Int(tone)) \(f(Date().timeIntervalSince(opened), 0))s running \(playing.isRunning) tone seconds \(f(moved / (2 * Double.pi * tone), 1))")
        }
        RunLoop.main.add(look, forMode: .common)
        app.run()
        withExtendedLifetime((engine, window, changes)) {}
    }
}

actor ToneLog: AudioChunkHandler {
    let opened: Date
    private(set) var lines: [String] = []

    init(opened: Date) { self.opened = opened }

    static func strength(_ samples: ArraySlice<Float>, tone: Double) -> Double {
        let step = 2 * cos(2 * Double.pi * tone / 16_000)
        var one = 0.0
        var two = 0.0
        for sample in samples {
            let next = Double(sample) + step * one - two
            two = one
            one = next
        }
        let power = one * one + two * two - step * one * two
        return max(0, power).squareRoot() * 2 / Double(max(1, samples.count))
    }

    func handle(_ chunk: AudioChunk) async throws {
        var hidden = 0.0
        var kept = 0.0
        var first = ""
        var start = 0
        while start < chunk.samples.count {
            let piece = chunk.samples[start..<min(start + 1_600, chunk.samples.count)]
            let (left, right) = (Self.strength(piece, tone: 440), Self.strength(piece, tone: 880))
            if start == 0 { first = "first piece left_out \(f(left, 4)) kept \(f(right, 4))" }
            hidden = max(hidden, left)
            kept = max(kept, right)
            start += 1_600
        }
        let from = chunk.startedAt.timeIntervalSince(opened)
        let until = chunk.endedAt.timeIntervalSince(opened)
        lines.append(
            "sound \(f(from, 0))s to \(f(until, 0))s loudest left_out \(f(hidden, 4)) kept \(f(kept, 4)) \(first)"
        )
    }

    func finishStretches() async {}
    func discardBuffered() async {}
    func discardWaiting() async -> Set<AudioSegment.Identity> { [] }
}

enum ReturnRuns {
    static let leftOutApp = "test.example.leftout"

    static func colors(_ image: CGImage) -> (magenta: Double, green: Double) {
        let (width, height) = (160, 100)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var magenta = 0
        var green = 0
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let (r, g, b) = (Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]))
            if r > 170, b > 170, g < 110 { magenta += 1 }
            if g > 170, r < 150, b < 150 { green += 1 }
        }
        let total = Double(width * height)
        return (Double(magenta) / total, Double(green) / total)
    }

    static func run(seconds: Int, leavesOut: Bool, probes: Bool) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("return: NOT ALLOWED") }
        let opened = Date()
        let folder = try scratch("return")
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = DatabaseKey.random()
        var exclusions = ExclusionList.defaults
        if leavesOut { exclusions.bundleIDs.insert(leftOutApp) }
        let list = exclusions
        var config = RecallConfig(dataDirectory: folder, transcriptionTier: .light)
        config.exclusions = list
        let context = CaptureContext(
            config: config, hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        )
        var state = RecordingState()
        state.callMode = true
        let frames = FrameRecorder(context: context, reportsSurveyCounts: true)
        let memory = WindowRecords()
        let tones = ToneLog(opened: opened)
        let sound = AudioRecorder(
            context: context, chunkHandler: tones,
            options: AudioRecorderOptions(streams: [.system], keepsSilence: true),
            silencedApps: {
                await SystemAudioPrivacy.silence(exclusions: list, memory: memory, detection: .shared)
            },
            windowEvents: BrowserWindowEvents(), watchesSleep: false, reportsStreamCounts: true
        )
        for source in [frames, sound] as [any CaptureSource] {
            await source.apply(state)
            try await source.start()
        }
        say("return began \(opened.ISO8601Format())")
        let first = AnswerRuns.replayd()
        var restarted: Date?
        var last = ("", "")
        while Date().timeIntervalSince(opened) < Double(seconds) {
            try await Task.sleep(for: .seconds(1))
            let since = Date().timeIntervalSince(opened)
            let now = (
                String(await frames.statusLine().prefix(110).filter { !$0.isNumber }),
                String(await sound.statusLine().prefix(110).filter { !$0.isNumber })
            )
            if now != last {
                say("return \(f(since, 0))s pictures: \(now.0) | sound: \(now.1)")
                last = now
            }
            if restarted == nil, AnswerRuns.replayd() != first {
                restarted = Date()
                say("return \(f(since, 0))s replayd restarted")
                if probes { Task { await probe(from: Date()) } }
            }
        }
        for source in [frames, sound] as [any CaptureSource] { await source.stop() }
        await sound.waitForChunkHandler()
        for line in await tones.lines { say("return " + line) }
        let reader = FrameReader(database: context.database, files: try context.mediaFiles.store())
        for segment in try context.database.video.segments(from: opened, to: Date()) {
            var seen = 0
            var magenta = 0.0
            var green = 1.0
            var at = segment.startedAt
            var start = ""
            while at <= segment.endedAt {
                if let frame = try reader.frame(nearest: at) {
                    let found = colors(try await reader.image(of: frame))
                    if seen == 0 {
                        start = "first picture left_out \(f(found.magenta, 3)) kept \(f(found.green, 3))"
                    }
                    seen += 1
                    magenta = max(magenta, found.magenta)
                    green = min(green, found.green)
                }
                at = at.addingTimeInterval(1)
            }
            say(
                "return video \(f(segment.startedAt.timeIntervalSince(opened), 0))s to \(f(segment.endedAt.timeIntervalSince(opened), 0))s pictures \(seen) most left_out \(f(magenta, 3)) least kept \(f(green, 3)) \(start)"
            )
        }
    }

    static func probe(from restarted: Date) async {
        await withTaskGroup(of: Void.self) { group in
            for round in 0..<40 {
                group.addTask {
                    try? await Task.sleep(for: .seconds(2 * round))
                    let asked = Date()
                    let answer = await AnswerRuns.answered(30) { answer in
                        SCShareableContent.getExcludingDesktopWindows(
                            false, onScreenWindowsOnly: false
                        ) { answer(AnswerRuns.text($1)) }
                    }
                    say(
                        "probe list asked \(f(asked.timeIntervalSince(restarted), 0))s after: \(answer) in \(f(Date().timeIntervalSince(asked), 1))s"
                    )
                }
                if round % 2 == 0 {
                    group.addTask {
                        try? await Task.sleep(for: .seconds(2 * round))
                        await probeStart(from: restarted)
                    }
                }
            }
        }
    }

    static func probeStart(from restarted: Date) async {
        guard let content = try? await SCShareableContent.everything(),
            let display = content.displays.first
        else { return say("probe start: no list") }
        let configuration = SCStreamConfiguration()
        configuration.width = 320
        configuration.height = 200
        nonisolated(unsafe) let stream = SCStream(
            filter: SCContentFilter(
                display: display, excludingApplications: [], exceptingWindows: []
            ),
            configuration: configuration, delegate: nil
        )
        let asked = Date()
        let answer = await AnswerRuns.answered(30) { answer in
            stream.startCapture { answer(AnswerRuns.text($0)) }
        }
        say(
            "probe start asked \(f(asked.timeIntervalSince(restarted), 0))s after: \(answer) in \(f(Date().timeIntervalSince(asked), 1))s"
        )
        _ = await AnswerRuns.answered(10) { answer in
            stream.stopCapture { answer(AnswerRuns.text($0)) }
        }
    }
}
