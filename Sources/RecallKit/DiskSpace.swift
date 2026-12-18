public enum DiskSpace: Equatable, Sendable {
    case enough
    case low
    case nearlyFull

    static let gigabyte: Int64 = 1_000_000_000

    public func next(freeBytes: Int64?) -> DiskSpace {
        guard let free = freeBytes else { return self }
        if free < Self.gigabyte { return .nearlyFull }
        if self == .nearlyFull, free < 2 * Self.gigabyte { return .nearlyFull }
        if free < 5 * Self.gigabyte { return .low }
        if self != .enough, free < 6 * Self.gigabyte { return .low }
        return .enough
    }

    public var note: String {
        switch self {
        case .enough: "disk has room again"
        case .low: "low disk space: the video hold ends at 6 GB free"
        case .nearlyFull: "disk almost full: recording paused until 2 GB is free"
        }
    }

    public func menuLine(videoEnabled: Bool, actionable: Bool) -> String? {
        switch self {
        case .enough: nil
        case .low where videoEnabled: "Low Disk: Video Paused"
        case .low: actionable ? "Low Disk Space…" : "Low Disk Space"
        case .nearlyFull: actionable ? "Free Up Disk Space…" : "Disk Almost Full"
        }
    }
}
