import RecallCore

public struct SpeakerLabels: Equatable, Sendable {
    public static let me = "Me"

    public let stream: AudioStream
    private var knownIDs: [String] = []

    public init(stream: AudioStream) {
        self.stream = stream
    }

    public var speakerCount: Int { knownIDs.count }

    public mutating func label(for speakerID: String?) -> String? {
        guard let speakerID, !speakerID.isEmpty else {
            return stream == .mic ? Self.me : nil
        }
        let index: Int
        if let known = knownIDs.firstIndex(of: speakerID) {
            index = known
        } else {
            knownIDs.append(speakerID)
            index = knownIDs.count - 1
        }
        if stream == .mic && index == 0 {
            return Self.me
        }
        return "Speaker \(index + 1)"
    }
}
