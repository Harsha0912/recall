import AppKit
import Foundation
import RecallCore

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

struct NoTranscripts: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
    func finishStretches() async {}
    func discardBuffered() async {}
    func discardWaiting() async -> Set<AudioSegment.Identity> { [] }
}

enum SessionRuns {
    static let counted: Set<String> = [
        "SELF", "replayd", "WindowServer", "coreaudiod", "tccd", "launchservicesd", "ControlCenter",
        "VTEncoderXPCService", "VTDecoderXPCService", "Stage", "systemstatusd", "com.apple.CodeSigningHelper",
    ]

    static func run(_ parts: Set<String>, work: Int, quiet: Int, label: String) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess(), AccessibilityReader.isTrusted else {
            return say("session \(label): NOT ALLOWED")
        }
        let folder = try scratch("session")
        defer { try? FileManager.default.removeItem(at: folder) }
        let began = ContinuousClock.now
        let context = try VideoRuns.context(folder, tier: .light)
        var state = RecordingState()
        state.visualTrial.steadySampling = parts.contains("steady")
        state.callMode = parts.contains("sound")
        var sources: [any CaptureSource] = []
        var recorder: FrameRecorder?
        if parts.contains("text") {
            nonisolated(unsafe) let pipeline = try CapturePipeline.live(
                config: context.config, store: context.database.moments, shortestUpdateGap: 30
            )
            sources.append(
                ScreenTextSource(
                    pipeline: pipeline,
                    interval: context.config.captureInterval,
                    secondsSinceInput: { ScreenTextSource.secondsSinceLastInput() }
                )
            )
        }
        if parts.contains("pictures") {
            let frames = FrameRecorder(context: context, reportsSurveyCounts: true)
            recorder = frames
            sources.append(frames)
        }
        if parts.contains("sound") {
            let memory = WindowRecords()
            sources.append(
                AudioRecorder(
                    context: context,
                    chunkHandler: NoTranscripts(),
                    options: AudioRecorderOptions(streams: [.system]),
                    silencedApps: {
                        await SystemAudioPrivacy.silence(
                            exclusions: .defaults, memory: memory, detection: .shared
                        )
                    },
                    windowEvents: BrowserWindowEvents(),
                    watchesSleep: false,
                    reportsStreamCounts: true
                )
            )
        }
        for source in sources {
            await source.apply(state)
            try await source.start()
        }
        let settle = 20.0
        for minute in 0..<(work + quiet) {
            let from = Double(minute) * 60 + (minute == 0 || minute == work ? settle : 0)
            let passed = (ContinuousClock.now - began) / .seconds(1)
            if from > passed { try await Task.sleep(for: .seconds(from - passed)) }
            let start = ContinuousClock.now
            let before = try ProcessTimes.read()
            let until = Double(minute + 1) * 60 - (ContinuousClock.now - began) / .seconds(1)
            try await Task.sleep(for: .seconds(max(5, until)))
            let after = try ProcessTimes.read()
            let wall = (ContinuousClock.now - start) / .seconds(1)
            let moved = ProcessTimes.moved(from: before, to: after)
            let shown = moved.filter { counted.contains($0.0) }.prefix(9).map {
                "\($0.0)=\(f($0.1 / wall * 100, 2))"
            }
            let phase = minute < work ? "work" : "quiet"
            say("session \(label) \(phase) \(minute) \(shown.joined(separator: " ")) resting=\(UserInput.isResting())")
        }
        if let recorder {
            let counts = await recorder.frameCounts()
            let lines = await recorder.ledger.snapshot.lines
            say("session \(label) kept \(counts.kept) seen \(counts.seen) saved \(counts.segmentsSaved) bytes \(counts.bytesWritten) \(String(lines.joined(separator: " | ").prefix(420)))")
        }
        let moments = try context.database.moments.count()
        say("session \(label) moments \(moments)")
        for source in sources { await source.stop() }
    }
}

@MainActor
enum WorkStage {
    static var maker = ScreenMaker(.document)
    static var pages: [(NSWindow, NSTextView)] = []
    static var tick = 0
    static var front = 0
    static var made = 8

    static func open(_ index: Int, shown: Bool) -> (NSWindow, NSTextView) {
        let screen = NSScreen.screens.max { $0.frame.width < $1.frame.width }?.frame ?? .zero
        let place = NSRect(
            x: screen.minX + CGFloat(20 + index * 41 % 260),
            y: screen.minY + CGFloat(40 + index * 29 % 120), width: 900, height: 580
        )
        let window = NSWindow(
            contentRect: place, styleMask: [.titled, .closable, .resizable], backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Note \(index)"
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = window.contentView?.bounds ?? .zero
        scroll.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(scroll)
        let text = scroll.documentView as? NSTextView ?? NSTextView()
        var lines: [String] = []
        for _ in 0..<120 { lines.append(maker.sentence(11)) }
        text.string = lines.joined(separator: "\n")
        window.orderFront(nil)
        if !shown { window.orderOut(nil) }
        return (window, text)
    }

    static func step() {
        tick += 1
        let page = pages[front].1
        if tick / 40 % 3 == 2 {
            page.scroll(NSPoint(x: 0, y: (tick * 23) % 1_400))
        } else {
            let word = maker.word() + " "
            page.textStorage?.insert(NSAttributedString(string: word), at: 0)
        }
        if tick % 80 == 0 {
            front = (front + 1) % pages.count
            pages[front].0.makeKeyAndOrderFront(nil)
        }
        if tick % 240 == 0 {
            let old = (front + 3) % pages.count
            pages[old].0.orderOut(nil)
            pages[old] = open(made, shown: true)
            made += 1
            pages[front].0.makeKeyAndOrderFront(nil)
        }
        if tick % 12 == 0, CGPreflightPostEventAccess() {
            CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: 500 + tick % 90, y: 400), mouseButton: .left
            )?.post(tap: .cghidEventTap)
        }
    }
    static func even(_ kind: String) {
        tick += 1
        let page = pages[0].1
        switch kind {
        case "typing":
            let letters = Array("abcdefghij")
            page.textStorage?.replaceCharacters(
                in: NSRange(location: 40 + tick % 30, length: 1),
                with: String(letters[tick % letters.count])
            )
        case "scrolling":
            page.scroll(NSPoint(x: 0, y: (tick * 23) % 1_400))
        case "switching":
            if tick % 4 == 0 { pages[tick / 4 % pages.count].0.makeKeyAndOrderFront(nil) }
        case "pointer":
            if CGPreflightPostEventAccess() {
                CGEvent(
                    mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: 500 + (tick * 7) % 90, y: 400), mouseButton: .left
                )?.post(tap: .cghidEventTap)
            }
        default: break
        }
    }

    static func runEven(_ kind: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        for index in 0..<8 { pages.append(open(index, shown: true)) }
        app.activate(ignoringOtherApps: true)
        pages[0].0.makeKeyAndOrderFront(nil)
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { even(kind) }
        }
        RunLoop.main.add(timer, forMode: .common)
        say("even stage \(kind) may_post \(CGPreflightPostEventAccess())")
        app.run()
    }

    static func run(work: Int, quiet: Int, hidden: Int) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        for index in 0..<8 { pages.append(open(index, shown: true)) }
        var extra: [NSWindow] = []
        for index in 0..<hidden { extra.append(open(100 + index, shown: false).0) }
        app.activate(ignoringOtherApps: true)
        pages[0].0.makeKeyAndOrderFront(nil)
        let began = Date()
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            let passed = Date().timeIntervalSince(began)
            if passed > Double(work + quiet) * 60 + 30 { exit(0) }
            guard passed < Double(work) * 60 else { return }
            MainActor.assumeIsolated { step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        say("work stage work \(work) quiet \(quiet) hidden \(hidden) may_post \(CGPreflightPostEventAccess())")
        app.run()
        withExtendedLifetime(extra) {}
    }
}
