import RecallCore

public struct SpeakerLabels: Equatable, Sendable {
    public static let me = "Me"

    public let stream: AudioStream
    private var knownIDs: [String] = []

    public init(stream: AudioStream) {
        self.stream = stream
    }

    public var speakerCount: Int { knownIDs.count }

    static func isNumbered(_ label: String) -> Bool {
        label.wholeMatch(of: /Speaker [1-9][0-9]*/) != nil
    }

    public mutating func label(for speakerID: String?) -> String? {
        guard let speakerID, !speakerID.allSatisfy(\.isWhitespace) else { return nil }
        let index: Int
        if let known = knownIDs.firstIndex(of: speakerID) {
            index = known
        } else {
            knownIDs.append(speakerID)
            index = knownIDs.count - 1
        }
        return "Speaker \(index + 1)"
    }
}
