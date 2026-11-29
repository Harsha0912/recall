import FluidAudio

/// Turns Recall's progress callback into the one FluidAudio's downloads take.
func fluidProgress(_ handler: ModelProgressHandler?, model: String) -> ProgressHandler? {
    guard let handler else { return nil }
    return { progress in handler(model, progress.fractionCompleted) }
}
