import Foundation

public struct ScreenSnapshot: Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String
    public var capturedAt: Date
    public var window: WindowPlace?

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        url: String? = nil,
        text: String,
        capturedAt: Date,
        window: WindowPlace? = nil
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.capturedAt = capturedAt
        self.window = window
    }
}
