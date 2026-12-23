import CryptoKit
import Foundation

public enum SignInError: Error, Equatable, Sendable, CustomStringConvertible {
    case refused(String)
    case stateMismatch
    case noCode
    case noRefreshToken
    case badAddress

    public var description: String {
        switch self {
        case .refused(let reason): "Google sign-in was refused: \(reason)."
        case .stateMismatch: "The sign-in answer did not come from the sign-in Recall started."
        case .noCode: "Google sent no sign-in code."
        case .noRefreshToken: "Google did not let Recall stay signed in. Try signing in again."
        case .badAddress: "Could not build the Google sign-in address."
        }
    }
}

public struct GoogleTokens: Equatable, Sendable, Decodable {
    public var accessToken: String
    public var expiresIn: Int
    public var refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
    }
}

public struct GoogleSignIn: Sendable {
    public static let scope = "https://www.googleapis.com/auth/drive.appdata"
    static let tokenURL = "https://oauth2.googleapis.com/token"

    public let client: GoogleClient
    public let redirect: URL
    public let verifier: String
    public let state: String

    public init(
        client: GoogleClient,
        redirect: URL,
        verifier: String = GoogleSignIn.randomToken(),
        state: String = GoogleSignIn.randomToken()
    ) {
        self.client = client
        self.redirect = redirect
        self.verifier = verifier
        self.state = state
    }

    public static func randomToken() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    public var challenge: String {
        Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public func authorizationURL() throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "accounts.google.com"
        parts.path = "/o/oauth2/v2/auth"
        parts.queryItems = [
            URLQueryItem(name: "client_id", value: client.id),
            URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
        ]
        guard let url = parts.url else { throw SignInError.badAddress }
        return url
    }

    public func code(fromCallback url: URL) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard value("state") == state else { throw SignInError.stateMismatch }
        if let error = value("error") { throw SignInError.refused(error) }
        guard let code = value("code"), !code.isEmpty else { throw SignInError.noCode }
        return code
    }

    public func tokenRequest(code: String) throws -> URLRequest {
        try Self.formRequest([
            ("code", code),
            ("code_verifier", verifier),
            ("client_id", client.id),
            ("client_secret", client.secret),
            ("redirect_uri", redirect.absoluteString),
            ("grant_type", "authorization_code"),
        ])
    }

    public static func refreshRequest(client: GoogleClient, refreshToken: String) throws
        -> URLRequest
    {
        try formRequest([
            ("refresh_token", refreshToken),
            ("client_id", client.id),
            ("client_secret", client.secret),
            ("grant_type", "refresh_token"),
        ])
    }

    static func formRequest(_ fields: [(String, String)]) throws -> URLRequest {
        guard let url = URL(string: tokenURL) else { throw SignInError.badAddress }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data(body.joined(separator: "&").utf8)
        return request
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
