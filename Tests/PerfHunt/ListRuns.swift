import AppKit
import CoreMedia
import Foundation
import RecallCore
import ScreenCaptureKit

@testable import RecallAudio
@testable import RecallScreen

private final class StopNote: NSObject, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?

    func take() -> String? {
        lock.withLock {
            defer { reason = nil }
            return reason
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { reason = ListRuns.full(error) }
    }
}

private final class Lane {
    let name: String
    let sound: Bool
    var stream: SCStream?
    var failing = 0
    var failedSince = 0.0
    var lastAnswer = "ok"
    let note = StopNote()

    init(_ name: String, sound: Bool) {
        self.name = name
        self.sound = sound
    }
}

enum ListRuns {
    static func full(_ error: (any Error)?) -> String {
        guard let error = error as NSError? else { return "ok" }
        var text = "error \(error.domain) \(error.code) \(error.localizedDescription)"
        if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " under \(under.domain) \(under.code)"
        }
        return text.replacingOccurrences(of: "\n", with: " ")
    }

    static func list(_ kind: String) async -> String {
        await AnswerRuns.answered(10) { answer in
            let done: @Sendable (SCShareableContent?, (any Error)?) -> Void = { content, error in
                guard error == nil, let content else { return answer(full(error)) }
                answer(content.displays.isEmpty ? "no displays" : "ok")
            }
            switch kind {
            case "current": SCShareableContent.getWithCompletionHandler(done)
            case "onscreen":
                SCShareableContent.getExcludingDesktopWindows(
                    true,
                    onScreenWindowsOnly: true,
                    completionHandler: done
                )
            default:
                SCShareableContent.getExcludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: false,
                    completionHandler: done
                )
            }
        }
    }

    static func once() async {
        _ = await MainActor.run { NSApplication.shared }
        say("list once \(await list("all"))")
    }

    static func otherProcess() async -> String {
        await AnswerRuns.answered(20) { answer in
            let task = Process()
            task.executableURL = Bundle.main.executableURL
            task.arguments = ["lists-once"]
            let pipe = Pipe()
            task.standardOutput = pipe
            guard (try? task.run()) != nil else { return answer("did not launch") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            answer(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
        }
    }

    static func windowServer() -> String {
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [Any]
        return "\(windows?.count ?? -1) windows"
    }

    private static func open(_ lane: Lane) async -> String {
        let found = await contents()
        guard let display = found.content?.displays.first else { return "list \(found.answer)" }
        let configuration = ScreenCaptureAudioSource.configuration
        if !lane.sound {
            configuration.capturesAudio = false
            configuration.width = display.width
            configuration.height = display.height
        }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: [],
            exceptingWindows: []
        )
        nonisolated(unsafe) let stream = SCStream(
            filter: filter,
            configuration: configuration,
            delegate: lane.note
        )
        let sink = SoundSink(tally: Tally())
        do {
            try stream.addStreamOutput(
                sink,
                type: lane.sound ? .audio : .screen,
                sampleHandlerQueue: AnswerRuns.queue
            )
        } catch {
            return "output \(full(error))"
        }
        let answer = await AnswerRuns.answered(10) { answer in
            stream.startCapture { answer(full($0)) }
        }
        if answer == "ok" {
            lane.stream = stream
            kept.append(sink)
        }
        return "start \(answer)"
    }

    nonisolated(unsafe) private static var kept: [SoundSink] = []

    private static func contents() async -> (content: SCShareableContent?, answer: String) {
        nonisolated(unsafe) var content: SCShareableContent?
        let answer = await AnswerRuns.answered(10) { answer in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) {
                content = $0
                answer(full($1))
            }
        }
        return (answer == "ok" ? content : nil, answer)
    }

    private static func close(_ lane: Lane) async -> String {
        guard let held = lane.stream else { return "none" }
        lane.stream = nil
        nonisolated(unsafe) let stream = held
        return await AnswerRuns.answered(10) { answer in stream.stopCapture { answer(full($0)) } }
    }

    static func run(seconds: Double) async throws {
        _ = await MainActor.run { NSApplication.shared }
        guard CGPreflightScreenCaptureAccess() else { return say("lists: NOT ALLOWED") }
        let began = ContinuousClock.now
        func at() -> Double { (ContinuousClock.now - began) / .seconds(1) }
        let lanes = [Lane("pictures", sound: false), Lane("sound", sound: true)]
        for lane in lanes { say("lists \(f(at(), 1))s \(lane.name) first \(await open(lane))") }
        var pid = AnswerRuns.replayd()
        var restarts = 0
        var failures = 0
        var looked = false
        while at() < seconds {
            let now = AnswerRuns.replayd()
            if now != pid {
                restarts += 1
                looked = false
                say("lists \(f(at(), 1))s replayd \(pid) now \(now)")
                pid = now
            }
            async let first = list("all")
            async let second = list("all")
            let answers = [await first, await second]
            for (lane, answer) in zip(lanes, answers) {
                if answer != "ok" {
                    failures += 1
                    if lane.failing == 0 { lane.failedSince = at() }
                    lane.failing += 1
                    if answer != lane.lastAnswer {
                        say("lists \(f(at(), 1))s \(lane.name) list: \(answer)")
                    }
                } else if lane.failing > 0 {
                    say(
                        "lists \(f(at(), 1))s \(lane.name) list ok after \(lane.failing) failures in \(f(at() - lane.failedSince, 1))s"
                    )
                    lane.failing = 0
                }
                lane.lastAnswer = answer
            }
            if !looked, lanes.contains(where: { $0.failing == 5 }) {
                looked = true
                say(
                    "lists \(f(at(), 1))s LONG FAILURE current: \(await list("current")) | onscreen: \(await list("onscreen")) | other process: \(await otherProcess()) | window server: \(windowServer()) | access \(CGPreflightScreenCaptureAccess())"
                )
                for lane in lanes {
                    say(
                        "lists \(f(at(), 1))s closed \(lane.name): \(await close(lane)) | then list: \(await list("all"))"
                    )
                }
            }
            for lane in lanes {
                let stopped = lane.note.take()
                if let stopped {
                    say("lists \(f(at(), 1))s \(lane.name) stopped: \(stopped)")
                    say("lists \(f(at(), 1))s \(lane.name) close: \(await close(lane))")
                }
                if lane.stream == nil {
                    say("lists \(f(at(), 1))s \(lane.name) again: \(await open(lane))")
                }
            }
            try await Task.sleep(for: .seconds(2))
        }
        say("lists done \(f(at(), 0))s restarts \(restarts) failed lists \(failures)")
    }
}
