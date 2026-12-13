public struct GoogleClient: Equatable, Sendable {
    public static let idKey = "RecallGoogleClientID"
    public static let secretKey = "RecallGoogleClientSecret"

    public var id: String
    public var secret: String

    public init(id: String, secret: String) {
        self.id = id
        self.secret = secret
    }

    public static func fromInfo(_ info: [String: Any]?) -> GoogleClient? {
        guard let id = info?[idKey] as? String, let secret = info?[secretKey] as? String,
            !id.isEmpty, !secret.isEmpty
        else { return nil }
        return GoogleClient(id: id, secret: secret)
    }
}
