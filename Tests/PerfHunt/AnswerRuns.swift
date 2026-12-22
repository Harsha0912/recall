import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallScreen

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
