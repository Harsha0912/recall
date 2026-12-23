public protocol ScreenSnapshotProvider {
    func snapshot() throws -> ScreenSnapshot?
    func forgetLastRead()
    var isRecallInFront: Bool { get }
}

extension ScreenSnapshotProvider {
    public func forgetLastRead() {}
    public var isRecallInFront: Bool { false }
}
