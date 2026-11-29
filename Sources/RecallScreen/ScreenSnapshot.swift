import Foundation

/// What was on screen at one instant, before we decide whether to keep it.
///
/// A snapshot becomes a `Moment` only after it passes the exclusion list and
/// the redactor. Keeping the two types apart makes that order hard to skip.
public struct ScreenSnapshot: Equatable, Sendable {
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String
    public var capturedAt: Date

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        url: String? = nil,
        text: String,
        capturedAt: Date
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.capturedAt = capturedAt
    }
}
