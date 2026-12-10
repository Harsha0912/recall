/// Which sound a piece of audio came from.
///
/// The microphone records you. System audio records what the Mac plays,
/// such as the other people on a call, and only runs while call mode is on.
/// The raw values are what the database stores.
public enum AudioStream: String, Codable, CaseIterable, Sendable {
    case mic
    case system
}
