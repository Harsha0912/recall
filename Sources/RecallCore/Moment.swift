import Foundation

public struct Moment: Identifiable, Equatable, Codable, Sendable {
    public enum Source: String, Codable, Sendable {
        case accessibility
        case ocr
    }

    public var id: UUID
    public var timestamp: Date
    public var appName: String
    public var bundleID: String
    public var windowTitle: String
    public var url: String?
    public var text: String
    public var source: Source
    public var updatedAt: Date?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        appName: String,
        bundleID: String,
        windowTitle: String,
        url: String? = nil,
        text: String,
        source: Source,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.url = url
        self.text = text
        self.source = source
        self.updatedAt = updatedAt
    }
}
