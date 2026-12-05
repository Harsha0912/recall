import CoreVideo
import Foundation
import RecallCore

public protocol FrameSource: AnyObject, Sendable {
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    func stop() async

    func leftOutNote() async -> String?
}

extension FrameSource {
    public func leftOutNote() async -> String? { nil }
}

public struct FrameSourceSettings: Equatable, Sendable {
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double
    public var exclusions: ExclusionList

    public init(resolutionScale: Double, maxFramesPerSecond: Double, exclusions: ExclusionList) {
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
        self.exclusions = exclusions
    }
}

public struct ScreenFrame: @unchecked Sendable {
    public var pixelBuffer: CVPixelBuffer
    public var capturedAt: Date
    public var displayID: UInt32

    public init(pixelBuffer: CVPixelBuffer, capturedAt: Date, displayID: UInt32) {
        self.pixelBuffer = pixelBuffer
        self.capturedAt = capturedAt
        self.displayID = displayID
    }

    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }
}

public enum FrameSourceError: Error, Equatable, CustomStringConvertible {
    case permissionMissing
    case noDisplays

    public var description: String {
        switch self {
        case .permissionMissing: "needs Screen Recording permission"
        case .noDisplays: "no displays found"
        }
    }
}
