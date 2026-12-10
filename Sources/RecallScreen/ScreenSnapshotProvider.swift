public protocol ScreenSnapshotProvider {
    func snapshot() throws -> ScreenSnapshot?
}
