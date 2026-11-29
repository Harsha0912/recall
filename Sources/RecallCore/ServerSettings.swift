/// The `server` part of `config.json`. Every field is optional.
///
///     "server": {"enabled": true, "port": 3939, "allowedOrigins": []}
///
/// The server is off unless `enabled` is true, because it lets any program
/// on this Mac that has the token read your history.
public struct ServerSettings: Equatable, Codable, Sendable {
    /// The port used when `port` is not set.
    public static let defaultPort = 3939

    /// Ports below 1024 need root on macOS, so they are not allowed.
    public static let portRange: ClosedRange<Int> = 1_024...65_535

    /// True starts the local server with the menu bar app. Off by default.
    public var enabled: Bool?
    /// The port on 127.0.0.1 the server listens on.
    public var port: Int?
    /// Web pages allowed to call the server from a browser, such as
    /// `http://localhost:5173`. Empty by default, so a web page you visit
    /// can never read your history, even if it guesses the port.
    public var allowedOrigins: [String]?

    public init(enabled: Bool? = nil, port: Int? = nil, allowedOrigins: [String]? = nil) {
        self.enabled = enabled
        self.port = port
        self.allowedOrigins = allowedOrigins
    }

    /// `enabled`, or false when it is not set.
    public var isEnabled: Bool { enabled ?? false }

    /// `port`, or `defaultPort` when it is not set.
    public var resolvedPort: Int { port ?? Self.defaultPort }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case enabled, port, allowedOrigins
    }
}
