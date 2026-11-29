/// Reports how far a model download (or first-time compile) has got.
///
/// `model` is a name people can read, such as "Parakeet v2 (English)", and
/// `fraction` runs from 0 to 1. The CLI prints it; the app does not need it.
/// It may be called from any thread.
public typealias ModelProgressHandler = @Sendable (_ model: String, _ fraction: Double) -> Void
