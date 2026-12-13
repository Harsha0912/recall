public protocol ScreenSnapshotProvider {
    func snapshot() throws -> ScreenSnapshot?
    func forgetLastRead()
}

extension ScreenSnapshotProvider {
    public func forgetLastRead() {}
}
