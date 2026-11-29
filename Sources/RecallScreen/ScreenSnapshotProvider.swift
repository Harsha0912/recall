/// Anything that can tell us what is on screen right now.
///
/// The real one reads the macOS accessibility API. Tests use a fake that
/// returns fixed snapshots, so the capture pipeline can be tested without
/// screen recording permission.
public protocol ScreenSnapshotProvider {
    /// Returns the current screen, or nil when there is nothing to read
    /// (for example, no app is in front or the screen is locked).
    func snapshot() throws -> ScreenSnapshot?
}
