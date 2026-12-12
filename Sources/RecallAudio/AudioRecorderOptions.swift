import RecallCore

public struct AudioRecorderOptions: Sendable {
    public var streams: Set<AudioStream>
    public var keepsSilence: Bool

    public init(streams: Set<AudioStream> = Set(AudioStream.allCases), keepsSilence: Bool = false) {
        self.streams = streams
        self.keepsSilence = keepsSilence
    }

    var rules: ChunkingRules {
        var rules = ChunkingRules.standard
        if keepsSilence {
            rules.silenceGate = nil
            rules.gatesOnSpeech = false
        }
        return rules
    }
}
