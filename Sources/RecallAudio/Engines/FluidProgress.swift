import FluidAudio

func fluidProgress(_ handler: ModelProgressHandler?, model: String) -> ProgressHandler? {
    guard let handler else { return nil }
    return { progress in handler(model, progress.fractionCompleted) }
}

func downloadProgress(_ handler: ModelProgressHandler?, model: String) -> ProgressHandler? {
    guard let handler else { return nil }
    return { progress in handler(model, min(1, progress.fractionCompleted * 2)) }
}
