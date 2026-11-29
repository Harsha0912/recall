import Foundation

/// One captured screen moment: what app was in front, what window, and the text on screen.
///
/// This is the row we save in the database and the thing search returns.
/// It only holds plain values so every module can use it without pulling in
/// screen capture or database code.
public struct Moment: Identifiable, Equatable, Codable, Sendable {
    /// How we got the text. Accessibility is exact and cheap. OCR is the fallback
    /// for apps that do not expose their text to the accessibility API.
    public enum Source: String, Codable, Sendable {
        case accessibility
        case ocr
    }

    public var id: UUID
    public var timestamp: Date
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    /// The page address when the front app is a browser. We keep it as a string
    /// because it goes straight into the search index and we never load it.
    public var url: String?
    public var text: String
    public var source: Source

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        appName: String,
        bundleID: String,
        windowTitle: String,
        url: String? = nil,
        text: String,
        source: Source
    ) {
        self.id = id
        self.timestamp = timestamp
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.source = source
    }
}
