import Foundation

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

    static let readOnlyToken = APIError(
        status: 403,
        code: "read_only_token",
        message: "The search page's token can only read. "
            + "Use the server token from `recall server token` to change anything."
    )

    static let busy = APIError(
        status: 503,
        code: "busy",
        message: "Recall took too long to answer. Try again shortly."
    )

    private enum CodingKeys: String, CodingKey {
        case code, message
    }
}
