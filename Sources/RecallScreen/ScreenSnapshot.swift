import Foundation

public struct ScreenSnapshot: Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String
    public var capturedAt: Date
    public var isBrowser: Bool?
    public var window: WindowPlace?

    package enum PixelText: Equatable, Sendable {
        case standard, emptyDocument, blocked
    }

    package var pixelText: PixelText = .standard
    package var isNewestPart = false

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        url: String? = nil,
        text: String,
        capturedAt: Date,
        isBrowser: Bool? = nil,
        window: WindowPlace? = nil
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.capturedAt = capturedAt
        self.isBrowser = isBrowser
        self.window = window
    }
}
