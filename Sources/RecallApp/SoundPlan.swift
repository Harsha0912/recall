import Foundation
import RecallAudio
import RecallCore

struct AudioCapture: Equatable, Sendable {
    var recording: Set<AudioStream>
    var unknown: Set<AudioStream>

    static let unknown = AudioCapture(recording: [], unknown: Set(AudioStream.allCases))

    init(recording: Set<AudioStream>, unknown: Set<AudioStream>) {
        self.recording = recording
        self.unknown = unknown.subtracting(recording)
    }

    init(_ state: MenuState) {
        guard state.isDatabaseOpen, state.openFailure == nil, !state.isAway, !state.isAsleep,
            let line = state.sourceLines.first(where: { $0.hasPrefix("Audio: ") })
        else {
            self = .unknown
            return
        }
        var recording: Set<AudioStream> = []
        var unknown: Set<AudioStream> = []
        for stream in AudioStream.allCases {
            let status = stream == .mic ? Self.micStatus(line) : state.systemStatus
            let wanted =
                stream == .mic
                ? state.control.recordsMicrophone : state.control.recordsSystemAudio
            if status.hasPrefix("recording") {
                recording.insert(stream)
            } else if !(status.hasPrefix("off") && !wanted || status.hasPrefix("needs ")
                || stream == .mic && status.hasPrefix("not connected"))
            {
                unknown.insert(stream)
            }
        }
        self.init(recording: recording, unknown: unknown)
    }

    private static func micStatus(_ line: String) -> String {
        guard line.hasPrefix("Audio: mic ") else { return "" }
        let status = line.dropFirst("Audio: mic ".count)
        return String(status[..<(status.range(of: ", system ")?.lowerBound ?? status.endIndex)])
    }
}

struct SoundRequest: Identifiable {
    enum Choice: Hashable {
        case cancel
        case play
    }

    let id = UUID()
    let plan: SoundPlan
}

struct SoundPlan: Equatable {
    let capture: AudioCapture
    let plan: PlaybackPlan

    init(_ capture: AudioCapture, gate: PreviewAudioGate) {
        self.capture = capture
        plan = gate.plan(recording: capture.recording)
    }

    static func == (lhs: SoundPlan, rhs: SoundPlan) -> Bool {
        lhs.capture == rhs.capture && lhs.plan.recording == rhs.plan.recording
            && lhs.heardPausing == rhs.heardPausing
    }

    var warning: [String] {
        let unknown = unknownStreams.map { stream in
            let doubt = "\(Self.name(stream)) status is unknown."
            guard plan.pausing.contains(stream) else { return doubt }
            return doubt + " If it is recording, it pauses while sound plays."
        }
        let lines = plan.warning + unknown
        return lines.isEmpty ? ["Recall is not recording audio right now."] : lines
    }

    var status: [String] {
        plan.status
            + unknownStreams.filter(plan.pausing.contains).map {
                "\(Self.name($0)), if recording, paused while Recall plays sound"
            }
    }

    func start(on gate: PreviewAudioGate, _ play: () -> Bool) -> PreviewAudioGate.Start {
        let current = SoundPlan(capture, gate: gate)
        guard current == self else { return .changed(current.plan) }
        return gate.start(confirmed: current.plan, recording: capture.recording, play)
    }

    private var heardPausing: Set<AudioStream> {
        plan.pausing.intersection(capture.recording.union(capture.unknown))
    }

    private var unknownStreams: [AudioStream] {
        AudioStream.allCases.filter(capture.unknown.contains)
    }

    private static func name(_ stream: AudioStream) -> String {
        stream == .mic ? "Microphone" : "System audio"
    }
}
