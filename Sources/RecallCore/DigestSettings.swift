import Foundation

public struct DigestSettings: Equatable, Codable, Sendable {
    public static let defaultHour = 3

    public static let hourRange: ClosedRange<Int> = 0...23

    public var enabled: Bool?
    public var hour: Int?
    public var plainTextFolder: String?

    public init(enabled: Bool? = nil, hour: Int? = nil, plainTextFolder: String? = nil) {
        self.enabled = enabled
        self.hour = hour
        self.plainTextFolder = plainTextFolder
    }

    public var isEnabled: Bool { enabled ?? false }

    public var resolvedHour: Int { hour ?? Self.defaultHour }

    public func plainTextFolderURL(home: URL = FileManager.default.homeDirectoryForCurrentUser)
        -> URL?
    {
        guard let path = plainTextFolder?.trimmingCharacters(in: .whitespaces), !path.isEmpty
        else { return nil }
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, hour, plainTextFolder
    }
}
