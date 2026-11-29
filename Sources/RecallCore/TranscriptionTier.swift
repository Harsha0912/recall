/// The user's choice of speech-to-text model size.
///
/// `auto` lets Recall look at the Mac's memory and pick. `light` and `heavy`
/// force a choice, for example to test the light model on a big machine.
public enum TranscriptionTier: String, Codable, CaseIterable, Sendable {
    case auto
    case light
    case heavy
}
