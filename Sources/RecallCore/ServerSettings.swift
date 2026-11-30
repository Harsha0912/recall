public struct ServerSettings: Equatable, Codable, Sendable {
    public static let defaultPort = 3939

    public static let portRange: ClosedRange<Int> = 1_024...65_535

    public var enabled: Bool?
    public var port: Int?
    public var allowedOrigins: [String]?

    public init(enabled: Bool? = nil, port: Int? = nil, allowedOrigins: [String]? = nil) {
        self.enabled = enabled
        self.port = port
        self.allowedOrigins = allowedOrigins
    }

    public var isEnabled: Bool { enabled ?? false }

    public var resolvedPort: Int { port ?? Self.defaultPort }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, port, allowedOrigins
    }
}
