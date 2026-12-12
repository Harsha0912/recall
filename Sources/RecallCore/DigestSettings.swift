public struct DigestSettings: Equatable, Codable, Sendable {
    public static let defaultHour = 3

    public static let hourRange: ClosedRange<Int> = 0...23

    public var enabled: Bool?
    public var hour: Int?

    public init(enabled: Bool? = nil, hour: Int? = nil) {
        self.enabled = enabled
        self.hour = hour
    }

    public var isEnabled: Bool { enabled ?? false }

    public var resolvedHour: Int { hour ?? Self.defaultHour }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, hour
    }
}
