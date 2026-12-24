import Foundation

public enum TranscriptionError: Error, Equatable, LocalizedError {
    case modelUnavailable(model: String, reason: String)
    case modelUnreachable(model: String, reason: String)
    case modelNotLoaded(model: String, reason: String)
    case unreadableAudio(String)
    case noTextForSound(level: Float)

    public var errorDescription: String? {
        switch self {
        case .modelUnavailable(let model, let reason), .modelUnreachable(let model, let reason):
            return """
                Could not load the \(model) model: \(reason)
                Recall downloads it once from Hugging Face (no account needed). \
                Check the internet connection and try again. Recorded audio stays saved, \
                and `recall transcribe --pending` transcribes it later.
                """
        case .modelNotLoaded(let model, let reason):
            return """
                Could not load the \(model) model: \(reason)
                Recorded audio stays saved. While Recall records, it tries again by itself, \
                and `recall transcribe --pending` transcribes it later.
                """
        case .unreadableAudio(let name):
            return "Could not read the audio in \(name)."
        case .noTextForSound(let level):
            let rounded = String(format: "%.3f", level)
            return "The engine returned no text for audio with sound in it (level \(rounded)). "
                + "It stays waiting and is tried again later."
        }
    }
}
