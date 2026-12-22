import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallKit
@testable import RecallScreen
@testable import RecallStorage

enum AnswerRuns {
    static let queue = DispatchQueue(label: "answers", attributes: .concurrent)

    static func replayd() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-x", "replayd"]
        let pipe = Pipe()
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return "unknown" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").joined(separator: ",")
    }

    static func answered(
        _ seconds: Double,
        _ call: @escaping @Sendable (@escaping @Sendable (String) -> Void) -> Void
    ) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let done = DispatchSemaphore(value: 0)
                let result = Tally()
                call { answer in
                    if answer != "ok" { result.add(answer, 1) }
                    done.signal()
                }
                guard done.wait(timeout: .now() + seconds) == .success else {
                    return continuation.resume(returning: "no answer")
                }
                continuation.resume(returning: result.take().keys.first ?? "ok")
            }
        }
    }

    static func text(_ error: (any Error)?) -> String {
        guard let error = error as NSError? else { return "ok" }
        return "error \(error.domain) \(error.code)"
    }

    static func run(_ name: String, calls: Int, gap: Int) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("answers \(name): NOT ALLOWED") }
        let content = try await SCShareableContent.everything()
        guard let display = content.displays.first else { throw FrameSourceError.noDisplays }
        let tally = Tally()
        let sink = SoundSink(tally: tally)
        let sound = name.hasPrefix("sound")
        nonisolated(unsafe) let filters = [
            SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []),
            SCContentFilter(
                display: display, excludingApplications: Array(content.applications.prefix(1)),
                exceptingWindows: []
            ),
        ]
        func make() throws -> SCStream {
            let configuration = ScreenCaptureAudioSource.configuration
            if !sound {
                configuration.capturesAudio = false
                configuration.width = display.width
                configuration.height = display.height
            }
            let stream = SCStream(filter: filters[0], configuration: configuration, delegate: nil)
            let output = DispatchQueue(label: "sink")
            if sound { try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: output) }
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: output)
            return stream
        }
        func start(_ stream: SCStream) async -> String {
            nonisolated(unsafe) let stream = stream
            return await answered(20) { answer in stream.startCapture { answer(text($0)) } }
        }
        func stop(_ stream: SCStream) async -> String {
            nonisolated(unsafe) let stream = stream
            return await answered(20) { answer in stream.stopCapture { answer(text($0)) } }
        }
        func change(_ stream: SCStream, _ index: Int) async -> String {
            nonisolated(unsafe) let stream = stream
            return await answered(20) { answer in
                stream.updateContentFilter(filters[index % 2]) { answer(text($0)) }
            }
        }
        func list() async -> String {
            await answered(20) { answer in
                SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) {
                    answer(text($1))
                }
            }
        }
        let launchedAs = replayd()
        var stream = try make()
        say("answers \(name) first start \(await start(stream)) replayd \(launchedAs)")
        let began = ContinuousClock.now
        func seconds() -> String { f((ContinuousClock.now - began) / .seconds(1), 0) }
        for index in 1...calls {
            var answer = "ok"
            var step = "filter"
            if name.hasSuffix("-filters") {
                answer = await change(stream, index)
            } else if name.hasSuffix("-restarts") {
                step = "stop"
                answer = await stop(stream)
                if answer == "ok" {
                    step = "start"
                    stream = try make()
                    answer = await start(stream)
                }
            } else {
                step = "list"
                answer = await list()
            }
            if answer != "ok" {
                say("answers \(name) call \(index) \(step) at \(seconds())s: \(answer) replayd before \(launchedAs) now \(replayd())")
                _ = tally.take()
                try await Task.sleep(for: .seconds(5))
                let still = tally.take().sorted { $0.key < $1.key }.map { "\($0.key)=\(f($0.value, 0))" }
                say("answers \(name) still arriving in 5s: \(still.joined(separator: " "))")
                say("answers \(name) list after: \(await list())")
                say("answers \(name) same call again: \(await change(stream, index + 1))")
                say("answers \(name) stop: \(await stop(stream))")
                stream = try make()
                say("answers \(name) new stream: \(await start(stream)) then filter \(await change(stream, index)) replayd \(replayd())")
                say("answers \(name) stop: \(await stop(stream))")
                return
            }
            if index % 1_000 == 0 { say("answers \(name) \(index) fine at \(seconds())s replayd \(replayd()) MB \(f(GrowthRuns.size()))") }
            if gap > 0 { try await Task.sleep(for: .milliseconds(gap)) }
        }
        say("answers \(name) all \(calls) answered in \(seconds())s, stop \(await stop(stream)) replayd \(replayd())")
    }
}

struct CountedChunks: AudioChunkHandler {
    let tally: Tally
    func handle(_ chunk: AudioChunk) async throws { tally.add("chunks") }
    func finishStretches() async {}
    func discardBuffered() async {}
    func discardWaiting() async -> Set<AudioSegment.Identity> { [] }
}

enum OutliveRuns {
    static func run(seconds: Int, alone: Bool) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("outlive: NOT ALLOWED") }
        let opened = Date()
        let folder = try scratch("outlive")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try VideoRuns.context(folder, tier: .light)
        var state = RecordingState()
        state.callMode = true
        let frames = FrameRecorder(context: context, reportsSurveyCounts: true)
        let memory = WindowRecords()
        let tally = Tally()
        let sound = AudioRecorder(
            context: context,
            chunkHandler: CountedChunks(tally: tally),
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
        for source in [frames, sound] as [any CaptureSource] {
            await source.apply(state)
            try await source.start()
        }
        if alone {
            Task {
                try await Task.sleep(for: .seconds(60))
                try await AnswerRuns.run("picture-filters", calls: 8_000, gap: 0)
            }
        }
        let began = ContinuousClock.now
        var lastDetail = -1
        var received = 0
        var chunks = 0.0
        while (ContinuousClock.now - began) / .seconds(1) < Double(seconds) {
            try await Task.sleep(for: .seconds(10))
            let snapshot = await frames.ledger.snapshot
            let counts = await frames.frameCounts()
            chunks += tally.take()["chunks"] ?? 0
            let totals = snapshot.lines.first { $0.hasPrefix("screen totals") } ?? ""
            say("outlive \(f((ContinuousClock.now - began) / .seconds(1), 0))s replayd \(AnswerRuns.replayd()) pictures +\(snapshot.received - received) kept \(counts.kept) sound_pieces \(f(chunks, 0)) \(totals.suffix(110))")
            received = snapshot.received
            say("outlive status \(await frames.statusLine().prefix(150)) | \(await sound.statusLine().prefix(150))")
            let heard = await sound.statusDetails().joined(separator: " | ")
            if Int((ContinuousClock.now - began) / .seconds(30)) != lastDetail {
                lastDetail = Int((ContinuousClock.now - began) / .seconds(30))
                say("outlive sound \(heard.prefix(300))")
                if lastDetail % 10 == 0 {
                    for line in FilterChangeCount.shared.lines { say("so far " + line) }
                }
            }
        }
        for line in FilterChangeCount.shared.lines { say("filters " + line) }
        await saved(context, "before stopping", since: opened)
        let stopping = Tally()
        let task = Task {
            for source in [frames, sound] as [any CaptureSource] { await source.stop() }
            stopping.add("stopped")
        }
        var stopped = false
        for _ in 0..<60 where !stopped {
            try await Task.sleep(for: .milliseconds(500))
            stopped = stopping.take()["stopped"] != nil
        }
        let counts = await frames.frameCounts()
        say("outlive stop finished within 30s: \(stopped) frames kept \(counts.kept) segments saved \(counts.segmentsSaved)")
        await saved(context, "after stopping", since: opened)
        withExtendedLifetime(task) {}
    }

    static func saved(_ context: CaptureContext, _ when: String, since opened: Date) async {
        do {
            let database = context.database
            let reader = FrameReader(database: database, files: try context.mediaFiles.store())
            let segments = try database.video.segments(from: opened, to: Date())
            say("outlive saved \(when): \(segments.count) videos")
            for segment in segments {
                var plays = 0
                var asked = 0
                var problem = ""
                for step in 0...4 {
                    let wanted = segment.startedAt.addingTimeInterval(
                        segment.endedAt.timeIntervalSince(segment.startedAt) * Double(step) / 4
                    )
                    guard let frame = try reader.frame(nearest: wanted) else { continue }
                    asked += 1
                    do {
                        let image = try await reader.image(of: frame)
                        if image.width > 0 { plays += 1 }
                    } catch {
                        problem = String(describing: error)
                    }
                }
                say("outlive video from \(f(segment.startedAt.timeIntervalSince(opened), 0))s to \(f(segment.endedAt.timeIntervalSince(opened), 0))s bytes \(segment.bytes) pictures read \(plays) of \(asked) \(problem.prefix(120))")
            }
        } catch {
            say("outlive saved \(when): could not check \(String(describing: error).prefix(160))")
        }
    }
}
