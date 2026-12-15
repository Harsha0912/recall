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
        case .enough: "disk has room again: recording as usual"
        case .low: "disk has under 5 GB free: screen video paused until 6 GB is free"
        case .nearlyFull: "disk has under 1 GB free: recording paused until 2 GB is free"
        }
    }

    public var menuLine: String? {
        switch self {
        case .enough: nil
        case .low: "Low Disk: Video Paused"
        case .nearlyFull: "Free Up Disk Space…"
        }
    }
}
