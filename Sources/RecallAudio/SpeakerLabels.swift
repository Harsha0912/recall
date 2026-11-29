import RecallCore

/// Turns a diarizer's speaker IDs into the names people read, such as
/// "Me" or "Speaker 2", and keeps each name the same for the whole session.
///
/// One value per stream. It remembers the order in which voices first spoke.
/// On the microphone the first voice is "Me", because the person at the Mac
/// is almost always the first one the mic hears, and later voices are
/// "Speaker 2", "Speaker 3". On system audio, which is the other people on a
/// call, voices are "Speaker 1", "Speaker 2" and so on.
///
/// Limits: the names reset when the app restarts, and the mic's "Speaker 2"
/// and system audio's "Speaker 2" are not the same person.
public struct SpeakerLabels: Equatable, Sendable {
    /// The name for the person at the Mac.
    public static let me = "Me"

    public let stream: AudioStream
    /// Diarizer IDs in the order they first spoke.
    private var knownIDs: [String] = []

    public init(stream: AudioStream) {
        self.stream = stream
    }

    /// How many different voices this session has heard.
    public var speakerCount: Int { knownIDs.count }

    /// The name for `speakerID`, remembering it if it is new.
    ///
    /// A nil or empty ID means the diarizer did not say who spoke, or did not
    /// run. On the mic that is still "Me". On system audio it stays unknown.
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
