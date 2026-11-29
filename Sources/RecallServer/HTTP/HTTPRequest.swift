import Foundation

/// One HTTP request, already read off the connection.
///
/// Header names are lowercased, because HTTP header names ignore case and
/// lowercase keys make lookups simple: `headers["authorization"]`.
public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    /// The path without the query, such as `/v1/search`.
    public var path: String
    /// The query parameters, already percent-decoded. Each name appears once.
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data

    public init(
        method: String,
        path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}
