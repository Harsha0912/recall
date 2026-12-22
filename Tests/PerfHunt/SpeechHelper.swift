import Darwin
import Foundation
import RecallAudio

enum SpeechHelper {
    static func sinceLaunch() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        let began = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        return (Date().timeIntervalSince1970 - began) * 1_000
    }

    static func run(_ which: String, hold: Bool, files: [String]) async throws {
        let chunk = Array(try AudioRuns.speech(files).prefix(30 * 16_000))
        let ready = sinceLaunch()
        let base = Usage.of()
        let watch = PeakWatch()
        var engine: (any TranscriptionEngine)?
        var check: SileroSpeechCheck?
        var speakers: [LiveSpeakers] = []
        if ["words", "all"].contains(which) { engine = SpeechModels.engine(for: .heavy) }
        if ["check", "all"].contains(which) { check = SileroSpeechCheck() }
        if which == "speakers" { speakers = [LiveSpeakers()] }
        if which == "all" { speakers = [LiveSpeakers(), LiveSpeakers()] }
        var first = 0.0
        for round in 0..<5 {
            _ = await check?.verdict(on: chunk)
            _ = try await engine?.transcribe(samples: chunk)
            for speaker in speakers { try await speaker.use(chunk) }
            if round == 0 { first = sinceLaunch() }
        }
        let peak = watch.take()
        watch.stop()
        try await Task.sleep(for: .seconds(1))
        let used = Usage.of()
        say(
            "speech \(which): base_MB \(f(base.footprint)) held_MB \(f(used.footprint - base.footprint)) "
                + "peak_MB \(f(peak - base.footprint)) launch_to_audio_ms \(f(ready, 0)) launch_to_first_result_ms \(f(first, 0)) "
                + "cpu_s \(f(used.cpu - base.cpu, 2))"
        )
        if hold { try await Task.sleep(for: .seconds(60)) }
    }

    final class LiveSpeakers {
        private let turns: ([Float]) async throws -> Void

        init() {
            let diarizer = SpeechModels.liveDiarizer()
            turns = { _ = try await diarizer.speakerTurns(samples: $0) }
        }

        func use(_ samples: [Float]) async throws { try await turns(samples) }
    }
}
