import RecallCore

/// Choices for `AudioRecorder` that the app leaves at their defaults and
/// `recall audio record` changes for manual tests.
public struct AudioRecorderOptions: Sendable {
    /// The streams it may record. The switches still apply on top.
    public var streams: Set<AudioStream>
    /// Keep plainly silent chunks too. For checking that a microphone works
    /// in a quiet room; the app never sets it.
    public var keepsSilence: Bool

    public init(streams: Set<AudioStream> = Set(AudioStream.allCases), keepsSilence: Bool = false) {
        self.streams = streams
        self.keepsSilence = keepsSilence
    }

    var rules: ChunkingRules {
        var rules = ChunkingRules.standard
        if keepsSilence {
            rules.silenceGate = nil
        }
        return rules
    }
}
