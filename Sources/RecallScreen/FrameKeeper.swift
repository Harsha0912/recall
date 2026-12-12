import Foundation

public struct FrameKeeper: Sendable {
    public static let defaultChangeLevel = 12
    public static let defaultMinChangedFraction = 0.001

    public var maxFramesPerSecond: Double
    public var changeLevel: Int
    public var minChangedFraction: Double

    private var lastKept: [UInt32: (thumbnail: LumaThumbnail, at: Date)] = [:]

    public init(
        maxFramesPerSecond: Double,
        changeLevel: Int = defaultChangeLevel,
        minChangedFraction: Double = defaultMinChangedFraction
    ) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.changeLevel = changeLevel
        self.minChangedFraction = minChangedFraction
    }

    public func shouldKeep(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) -> Bool {
        guard let last = lastKept[displayID] else { return true }
        let minimumGap = 1 / maxFramesPerSecond
        let gap = date.timeIntervalSince(last.at)
        guard gap < 0 || gap >= minimumGap - 0.01 else { return false }
        return (changedFraction(thumbnail, displayID: displayID) ?? 1) >= minChangedFraction
    }

    public func changedFraction(_ thumbnail: LumaThumbnail, displayID: UInt32) -> Double? {
        lastKept[displayID].map {
            thumbnail.changedFraction(comparedTo: $0.thumbnail, level: changeLevel)
        }
    }

    public mutating func markKept(_ thumbnail: LumaThumbnail, displayID: UInt32, at date: Date) {
        lastKept[displayID] = (thumbnail, date)
    }

    public mutating func reset() {
        lastKept = [:]
    }
}
