import Foundation

/// Why audio could not be turned into text.
public enum TranscriptionError: Error, Equatable, LocalizedError {
    /// The model is not on disk and could not be downloaded or loaded, for
    /// example because the Mac is offline. The audio stays saved, so
    /// `recall transcribe --pending` can catch up later.
    case modelUnavailable(model: String, reason: String)
    /// The audio file could not be read or converted.
    case unreadableAudio(String)

    public var errorDescription: String? {
        switch self {
        case .modelUnavailable(let model, let reason):
            return """
                Could not load the \(model) model: \(reason)
                Recall downloads it once from Hugging Face (no account needed). \
                Check the internet connection and try again. Recorded audio stays saved, \
                and `recall transcribe --pending` transcribes it later.
                """
        case .unreadableAudio(let name):
            return "Could not read the audio in \(name)."
        }
    }
}
