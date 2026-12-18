public enum CaptureVisibility: Hashable, Sendable {
    case eligible
    case localOnly(windowIDs: Set<UInt32>)

    public var isLocalOnly: Bool { self != .eligible }

    public func merged(with other: CaptureVisibility) -> CaptureVisibility {
        switch (self, other) {
        case (.eligible, _): other
        case (_, .eligible): self
        case (.localOnly(let mine), .localOnly(let theirs)):
            .localOnly(windowIDs: mine.union(theirs))
        }
    }
}
