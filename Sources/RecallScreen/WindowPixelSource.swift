import CoreGraphics
import Foundation

public struct WindowPlace: Equatable, Sendable {
    public var processID: Int32
    public var frame: CGRect

    public init(processID: Int32, frame: CGRect) {
        self.processID = processID
        self.frame = frame
    }
}

public struct WindowRequest: Equatable, Sendable {
    public var place: WindowPlace
    public var windowTitle: String
    public var notBefore: Date

    public init(place: WindowPlace, windowTitle: String, notBefore: Date) {
        self.place = place
        self.windowTitle = windowTitle
        self.notBefore = notBefore
    }
}

public struct WindowPicture: @unchecked Sendable {
    public var image: CGImage
    public var capturedAt: Date
    public var pixelsPerPoint: Double

    public init(image: CGImage, capturedAt: Date, pixelsPerPoint: Double) {
        self.image = image
        self.capturedAt = capturedAt
        self.pixelsPerPoint = pixelsPerPoint
    }
}

public protocol WindowPixelSource: Sendable {
    func latestPictureTime(for request: WindowRequest) -> Date?
    func picture(for request: WindowRequest) -> WindowPicture?
}
