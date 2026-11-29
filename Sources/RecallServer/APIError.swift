import Foundation

/// An error the REST API and the MCP tools show to the caller.
///
/// `code` is a short word a program can check, and `message` says in plain
/// words what went wrong and how to fix it.
public struct APIError: Error, Equatable, Encodable, Sendable {
    public var status: Int
    public var code: String
    public var message: String

    public init(status: Int, code: String, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    public static func badRequest(_ message: String) -> APIError {
        APIError(status: 400, code: "bad_request", message: message)
    }

    public static func notFound(_ message: String) -> APIError {
        APIError(status: 404, code: "not_found", message: message)
    }

    static let unauthorized = APIError(
        status: 401,
        code: "unauthorized",
        message: "Send the token as Authorization: Bearer <token>. "
            + "Run `recall server token` to find it."
    )

    /// Status is left out of the JSON body because the HTTP status says it.
    private enum CodingKeys: String, CodingKey {
        case code, message
    }
}
