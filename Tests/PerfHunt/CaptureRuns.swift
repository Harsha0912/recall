import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Double] = [:]

    func add(_ name: String, _ amount: Double = 1) {
        lock.withLock { counts[name, default: 0] += amount }
    }

    func take() -> [String: Double] {
        lock.withLock {
            defer { counts = [:] }
            return counts
        }
    }
}

final class SoundSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let tally: Tally
    init(tally: Tally) { self.tally = tally }
    func stream(
        _ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .audio else { return tally.add("sound_pictures") }
        tally.add("sound_buffers")
        tally.add("sound_samples", Double(buffer.numSamples))
    }
}

enum ProcessTimes {
    static func read() throws -> [String: Double] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,time=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        var found: [String: Double] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]) else { continue }
            let seconds = parts[1].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            let name = pid == getpid() ? "SELF" : URL(fileURLWithPath: String(parts[2])).lastPathComponent
            found["\(name)#\(pid)"] = seconds
        }
        return found
    }

    static func moved(from old: [String: Double], to new: [String: Double]) -> [(String, Double)] {
        var sums: [String: Double] = [:]
        for (key, value) in new {
            let name = String(key.split(separator: "#")[0])
            sums[name, default: 0] += value - (old[key] ?? 0)
        }
        return sums.filter { $0.value > 0 }.sorted { $0.value > $1.value }
    }

    static func machine() -> Double {
        var info = host_cpu_load_info()
        var size = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size
        )
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Double(info.cpu_ticks.0) / 100 + Double(info.cpu_ticks.1) / 100
            + Double(info.cpu_ticks.3) / 100
    }
}

enum CaptureRuns {
    static let watched: Set<String> = [
        "replayd", "SELF", "WindowServer", "runningboardd", "launchservicesd", "tccd", "coreaudiod",
        "ControlCenter", "VTEncoderXPCService", "systemstatusd",
    ]

    static func notable(_ moved: [(String, Double)]) -> [(String, Double)] {
        moved.filter { watched.contains($0.0) } + moved.filter { !watched.contains($0.0) }.prefix(2)
    }

    typealias Finish = @Sendable () async -> Void

    static func repeating(
        every gap: Duration,
        _ work: @escaping @Sendable () async -> Void
    ) -> Finish {
        let task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: gap)
                guard !Task.isCancelled else { return }
                await work()
            }
        }
        return { task.cancel() }
    }

    static func notices() {
        let options: CGWindowListOption = [.optionOnScreenOnly]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        var owners: [String: Int] = [:]
        for window in list {
            let owner = window[kCGWindowOwnerName as String] as? String ?? "unnamed"
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            owners["\(owner)@\(layer)", default: 0] += 1
        }
        let line = owners.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" }
        say("on-screen \(line.joined(separator: " ")) seconds_since_input \(f(UserInput.secondsSinceLast()))")
    }

    static func run(_ mode: String, seconds: Double, times: Int = 1) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else {
            say("capture \(mode): NOT ALLOWED")
            return
        }
        let folder = try scratch("capture")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .light)
        let tally = Tally()
        var finish: [Finish] = []
        var report: [@Sendable () async -> [String]] = []
        for part in mode.split(separator: "+").map(String.init) {
            switch part {
            case "nothing": break
            case "shortstreams":
                try await shortStreams(context: context, tally: tally, finish: &finish)
            case "shotsexcluding":
                try await stream("shotsexcluding", context: context, tally: tally, finish: &finish)
            case "lists1", "lists3":
                let count = part == "lists1" ? 1 : 3
                finish.append(
                    repeating(every: .seconds(2)) {
                        for _ in 0..<count {
                            let start = ContinuousClock.now
                            let found = try? await SCShareableContent.everything()
                            tally.add(found == nil ? "list_failed" : "lists")
                            tally.add("list_ms", (ContinuousClock.now - start) / .milliseconds(1))
                            tally.add("windows", Double(found?.windows.count ?? 0))
                        }
                    }
                )
            case "screenlist":
                finish.append(
                    repeating(every: .seconds(2)) {
                        let start = ContinuousClock.now
                        let found = try? await SCShareableContent.excludingDesktopWindows(
                            false, onScreenWindowsOnly: true
                        )
                        tally.add(found == nil ? "list_failed" : "lists")
                        tally.add("list_ms", (ContinuousClock.now - start) / .milliseconds(1))
                        tally.add("windows", Double(found?.windows.count ?? 0))
                    }
                )
            case "survey":
                let survey = CaptureSurvey(exclusions: .defaults)
                finish.append(
                    repeating(every: .seconds(2)) {
                        let start = ContinuousClock.now
                        let done = (try? await survey.take()) != nil
                        tally.add(done ? "surveys" : "survey_failed")
                        tally.add("survey_ms", (ContinuousClock.now - start) / .milliseconds(1))
                    }
                )
            case "picture", "pictureall", "pictureapps", "picturewindows", "samefilter", "shots", "shotstwo":
                try await stream(part, context: context, tally: tally, finish: &finish)
            case let other where other.hasPrefix("px."):
                try await stream(part, context: context, tally: tally, finish: &finish)
            case "raw16", "raw48", "rawquiet", "rawboth":
                let content = try await SCShareableContent.everything()
                guard let display = content.displays.first else { throw FrameSourceError.noDisplays }
                let configuration = ScreenCaptureAudioSource.configuration
                if part == "raw48" {
                    configuration.sampleRate = 48_000
                    configuration.channelCount = 2
                }
                let filter =
                    part == "rawquiet"
                    ? SCContentFilter(display: display, including: [], exceptingWindows: [])
                    : SCContentFilter(
                        display: display, excludingApplications: [], exceptingWindows: []
                    )
                let sink = SoundSink(tally: tally)
                let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
                try stream.addStreamOutput(
                    sink, type: .audio, sampleHandlerQueue: DispatchQueue(label: "sink")
                )
                if part == "rawboth" {
                    try stream.addStreamOutput(
                        sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "sink-screen")
                    )
                }
                try await stream.startCapture()
                nonisolated(unsafe) let held = stream
                finish.append {
                    try? await held.stopCapture()
                    withExtendedLifetime(sink) {}
                }
            case "sound", "soundrefresh":
                let detection = BrowserDetection.shared
                let memory = WindowRecords()
                let input = SystemAudioInput(
                    silencedApps: {
                        await SystemAudioPrivacy.silence(
                            exclusions: .defaults, memory: memory, detection: detection
                        )
                    },
                    source: ScreenCaptureAudioSource(reportsDelivery: true),
                    windowEvents: BrowserWindowEvents(
                        host: LiveBrowserWatchHost(detection: detection, exclusions: .defaults)
                    ),
                    refreshInterval: part == "sound" ? nil : .seconds(2),
                    outputWatch: CoreAudioOutputWatch(),
                    reportsSurveyCounts: true
                )
                try await input.start(
                    onSamples: { tally.add("sound_s", Double($0.samples.count) / 16_000) },
                    onStop: { _ in tally.add("sound_stopped") }
                )
                finish.append { await input.stop() }
                report.append { input.statusDetails() }
            case "record", "steady", "paused":
                let recorder = FrameRecorder(context: context, reportsSurveyCounts: true)
                var state = RecordingState()
                state.visualTrial.steadySampling = part == "steady"
                state.paused = part == "paused"
                await recorder.apply(state)
                try await recorder.start()
                finish.append { await recorder.stop() }
                report.append {
                    let counts = await recorder.frameCounts()
                    return await recorder.ledger.snapshot.lines
                        + ["seen \(counts.seen) kept \(counts.kept)"]
                }
            default: throw CocoaError(.featureUnsupported)
            }
        }
        try await Task.sleep(for: .seconds(6))
        for lines in report { say("  before \(mode): " + (await lines()).joined(separator: " | ")) }
        for time in 0..<times {
            let resting = UserInput.isResting()
            _ = tally.take()
            let machine = ProcessTimes.machine()
            let before = try ProcessTimes.read()
            let start = ContinuousClock.now
            try await Task.sleep(for: .seconds(seconds))
            let after = try ProcessTimes.read()
            let wall = (ContinuousClock.now - start) / .seconds(1)
            let busy = ProcessTimes.machine() - machine
            let counts = tally.take()
            let moved = ProcessTimes.moved(from: before, to: after)
            let percent = { (value: Double) in f(value / wall * 100, 2) }
            let named = { (name: String) in percent(moved.first { $0.0 == name }?.1 ?? 0) }
            say(
                "capture \(mode)\(times > 1 ? "#\(time)" : ""): replayd \(named("replayd")) self \(named("SELF")) "
                    + "WindowServer \(named("WindowServer")) machine \(percent(busy)) "
                    + "resting \(resting)->\(UserInput.isResting()) all "
                    + notable(moved).map { "\($0.0.replacingOccurrences(of: " ", with: "_"))=\(percent($0.1))" }
                    .joined(separator: " ")
                    + " counts "
                    + counts.sorted { $0.key < $1.key }.map { "\($0.key)=\(f($0.value, 1))" }
                    .joined(separator: " ")
            )
        }
        for lines in report { say("  after \(mode): " + (await lines()).joined(separator: " | ")) }
        for end in finish { await end() }
    }

    private static func shortStreams(
        context: CaptureContext, tally: Tally, finish: inout [Finish]
    ) async throws {
        let policy = context.visualRecord
        let settings = FrameSourceSettings(
            resolutionScale: policy.resolutionScale, maxFramesPerSecond: policy.maxFramesPerSecond,
            exclusions: .defaults
        )
        let (content, plan) = try await CaptureSurvey(exclusions: .defaults).take()
        guard let display = content.displays.max(by: { $0.width * $0.height < $1.width * $1.height })
        else { throw FrameSourceError.noDisplays }
        nonisolated(unsafe) let filter = content.filter(for: display, plan: plan)
        nonisolated(unsafe) let shown = display
        finish.append(
            repeating(every: .seconds(1)) {
                let arrived = AsyncStream<Void>.makeStream()
                do {
                    let short = try DisplayStream(
                        display: shown, filter: filter, settings: settings,
                        fillTicket: { _ in nil },
                        onFrame: { _ in arrived.continuation.yield() },
                        onStop: { _ in arrived.continuation.finish() }
                    )
                    try await short.start()
                    let limit = Task {
                        try? await Task.sleep(for: .milliseconds(700))
                        arrived.continuation.finish()
                    }
                    var frames = arrived.stream.makeAsyncIterator()
                    tally.add(await frames.next() == nil ? "short_empty" : "short_pictures")
                    limit.cancel()
                    short.retire()
                    await short.stop()
                } catch { tally.add("short_failed") }
            }
        )
    }

    private static func stream(
        _ part: String,
        context: CaptureContext,
        tally: Tally,
        finish: inout [Finish]
    ) async throws {
        let policy = context.visualRecord
        let settings = FrameSourceSettings(
            resolutionScale: policy.resolutionScale,
            maxFramesPerSecond: policy.maxFramesPerSecond,
            exclusions: .defaults
        )
        let (content, plan) = try await CaptureSurvey(exclusions: .defaults).take()
        guard let display = content.displays.max(by: { $0.width * $0.height < $1.width * $1.height })
        else { throw FrameSourceError.noDisplays }
        nonisolated(unsafe) let filter: SCContentFilter
        switch part {
        case "shotsexcluding", "pictureall":
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        case "pictureapps":
            filter = SCContentFilter(
                display: display, excludingApplications: Array(content.applications.prefix(3)),
                exceptingWindows: []
            )
        case "picturewindows":
            filter = SCContentFilter(
                display: display, excludingWindows: Array(content.windows.prefix(5))
            )
        default:
            filter = content.filter(for: display, plan: plan)
        }
        if part.hasPrefix("shots") {
            let scale = Double(filter.pointPixelScale) * settings.resolutionScale
            nonisolated(unsafe) let configuration = DisplayStream.configuration(
                width: Int(Double(display.width) * scale),
                height: Int(Double(display.height) * scale),
                settings: settings
            )
            finish.append(
                repeating(every: .seconds(part == "shotstwo" ? 2 : 1)) {
                    let done = await withCheckedContinuation { reply in
                        SCScreenshotManager.captureSampleBuffer(
                            contentFilter: filter, configuration: configuration
                        ) { buffer, _ in reply.resume(returning: buffer != nil) }
                    }
                    tally.add(done ? "shots" : "shot_failed")
                }
            )
            return
        }
        if part.hasPrefix("px.") {
            let wanted = Set(part.dropFirst(3).split(separator: ".").map(String.init))
            let scale = Double(filter.pointPixelScale) * settings.resolutionScale
            var width = Double(display.width) * scale
            var height = Double(display.height) * scale
            if wanted.contains("half") { width /= 2; height /= 2 }
            if wanted.contains("tenth") { width /= 10; height /= 10 }
            let configuration = DisplayStream.configuration(
                width: Int(width), height: Int(height), settings: settings
            )
            for word in wanted where word.hasPrefix("every") {
                configuration.minimumFrameInterval = CMTime(
                    seconds: Double(word.dropFirst(5)) ?? 2, preferredTimescale: 600
                )
            }
            if wanted.contains("bgra") { configuration.pixelFormat = kCVPixelFormatType_32BGRA }
            if wanted.contains("nv12") {
                configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            }
            if wanted.contains("queue8") { configuration.queueDepth = 8 }
            if wanted.contains("queue3") { configuration.queueDepth = 3 }
            if wanted.contains("cursor") { configuration.showsCursor = true }
            if wanted.contains("noshadow") { configuration.ignoreShadowsDisplay = true }
            if wanted.contains("nominal") { configuration.captureResolution = .nominal }
            if wanted.contains("corner") {
                configuration.sourceRect = CGRect(x: 0, y: 0, width: 64, height: 64)
                configuration.width = 64
                configuration.height = 64
            }
            let plain = SCContentFilter(
                display: display, excludingApplications: [], exceptingWindows: []
            )
            let sink = SoundSink(tally: tally)
            let raw = SCStream(
                filter: wanted.contains("plain") ? plain : filter,
                configuration: configuration, delegate: nil
            )
            let queue = DispatchQueue(label: "sink")
            try raw.addStreamOutput(sink, type: .screen, sampleHandlerQueue: queue)
            try await raw.startCapture()
            nonisolated(unsafe) let held = raw
            finish.append {
                try? await held.stopCapture()
                withExtendedLifetime(sink) {}
            }
            return
        }
        let stream = try DisplayStream(
            display: display,
            filter: filter,
            settings: settings,
            fillTicket: { _ in nil },
            onFrame: { _ in tally.add("pictures") },
            onStop: { _ in tally.add("stream_stopped") }
        )
        try await stream.start()
        if part == "samefilter" {
            finish.append(
                repeating(every: .seconds(2)) {
                    tally.add(await stream.update(filter) ? "updates" : "update_failed")
                }
            )
        }
        finish.append {
            stream.retire()
            await stream.stop()
        }
    }
}

@MainActor
enum WindowStage {
    static func run(shown: Int, hidden: Int, changing: Bool, active: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        var windows: [NSWindow] = []
        var labels: [NSTextField] = []
        for index in 0..<(shown + hidden) {
            let screen = NSScreen.screens.max { $0.frame.width < $1.frame.width }?.frame ?? .zero
            let place = NSRect(
                x: screen.minX + CGFloat(20 + index * 37 % 800),
                y: screen.minY + CGFloat(60 + index * 23 % 400), width: 420, height: 260
            )
            let window = NSWindow(
                contentRect: place, styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.title = "Note \(index)"
            let label = NSTextField(wrappingLabelWithString: "Generated note \(index)")
            label.frame = NSRect(x: 10, y: 10, width: 400, height: 240)
            window.contentView?.addSubview(label)
            window.orderFront(nil)
            if index >= shown { window.orderOut(nil) }
            windows.append(window)
            labels.append(label)
        }
        app.activate(ignoringOtherApps: true)
        var step = 0
        let change = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                step += 1
                guard changing, let label = labels.prefix(max(1, shown)).last else { return }
                label.stringValue = (0..<30).map { "word\($0 * step % 977)" }.joined(separator: " ")
            }
        }
        RunLoop.main.add(change, forMode: .common)
        let mayPost = CGPreflightPostEventAccess()
        var side = 0.0
        let input = Timer(timeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard active, mayPost else { return }
                side = side == 0 ? 3 : 0
                CGEvent(
                    mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: 640 + side, y: 400), mouseButton: .left
                )?.post(tap: .cghidEventTap)
            }
        }
        RunLoop.main.add(input, forMode: .common)
        say("stage shown \(shown) hidden \(hidden) changing \(changing) active \(active) may_post \(mayPost)")
        app.run()
        withExtendedLifetime(windows) {}
    }
}
