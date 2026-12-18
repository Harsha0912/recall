import Foundation

public struct FrameKeeper: Sendable {
    public static let defaultChangeLevel = 12
    public static let defaultMinChangedFraction = 0.001
    public static let steadyFramesPerSecond = 1.0
    static let steadyShortestGap: TimeInterval = 0.9

    public var maxFramesPerSecond: Double
    public var changeLevel: Int
    public var minChangedFraction: Double
    public private(set) var steady = false

    private var lastKept: [UInt32: (thumbnail: LumaThumbnail?, at: Date)] = [:]

    var shortestGap: TimeInterval {
        steady ? Self.steadyShortestGap : 1 / maxFramesPerSecond - 0.01
    }

    public init(
        maxFramesPerSecond: Double,
        changeLevel: Int = defaultChangeLevel,
        minChangedFraction: Double = defaultMinChangedFraction
    ) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.changeLevel = changeLevel
        self.minChangedFraction = minChangedFraction
    }

    public init(steady: Bool, maxFramesPerSecond: Double) {
        self.init(maxFramesPerSecond: steady ? Self.steadyFramesPerSecond : maxFramesPerSecond)
        self.steady = steady
    }

    public func shouldKeep(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) -> Bool {
        shouldKeep(
            changed: changedFraction(thumbnail, displayID: displayID),
            displayID: displayID,
            at: date
        )
    }

    public func shouldKeep(changed: Double?, displayID: UInt32, at date: Date) -> Bool {
        guard let last = lastKept[displayID] else { return true }
        let gap = date.timeIntervalSince(last.at)
        guard gap < 0 || gap >= shortestGap else { return false }
        return steady || (changed ?? 1) >= minChangedFraction
    }

    public func changedFraction(_ thumbnail: LumaThumbnail, displayID: UInt32) -> Double? {
        guard let previous = lastKept[displayID]?.thumbnail else { return nil }
        return thumbnail.changedFraction(comparedTo: previous, level: changeLevel)
    }

    func lastKeptAt(displayID: UInt32) -> Date? {
        lastKept[displayID]?.at
    }

    public mutating func markKept(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) {
        lastKept[displayID] = (thumbnail, date)
    }

    mutating func forgetThumbnail(displayID: UInt32) {
        lastKept[displayID]?.thumbnail = nil
    }

    public mutating func reset() {
        lastKept = [:]
    }
}
