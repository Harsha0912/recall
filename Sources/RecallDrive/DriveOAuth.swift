import CryptoKit
import Foundation

public struct DriveTokens: Sendable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date

    public init(accessToken: String, refreshToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public struct DriveOAuth: Sendable {
    typealias Callback =
        @Sendable (
            String, @escaping @Sendable (URL) async throws -> Void
        ) async throws -> (code: String, redirect: URL)

    private static let scope = "https://www.googleapis.com/auth/drive.appdata"
    private let clientID: String
    private let callback: Callback
    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(clientID: String) {
        self.init(clientID: clientID, callback: DriveLoopback().code) { request in
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            return try await session.data(for: request, delegate: NoRedirects())
        }
    }

    init(
        clientID: String,
        callback: @escaping Callback,
        send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.clientID = clientID
        self.callback = callback
        self.send = send
    }

    public func authorize(
        open: @escaping @MainActor @Sendable (URL) -> Bool
    ) async throws -> DriveTokens {
        let state = Self.nonce()
        let verifier = Self.nonce()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let grant = try await callback(state) { redirect in
            var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
            page?.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirect.absoluteString),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scope),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            guard let url = page?.url, await open(url) else { throw DriveLoopbackError.browser }
        }
        return try await exchange([
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": grant.code,
            "redirect_uri": grant.redirect.absoluteString,
            "code_verifier": verifier,
        ])
    }

    public func refresh(_ refreshToken: String) async throws -> DriveTokens {
        try await exchange([
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refreshToken,
        ])
    }

    public func revoke(_ token: String) async throws {
        _ = try await post("revoke", ["token": token])
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int
        let tokenType: String
        let scope: String?
    }

    private func exchange(_ fields: [String: String]) async throws -> DriveTokens {
        let data = try await post("token", fields)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let reply = try? decoder.decode(TokenResponse.self, from: data),
            reply.tokenType.lowercased() == "bearer",
            reply.scope == nil || reply.scope == Self.scope,
            !reply.accessToken.isEmpty, reply.expiresIn > 0,
            let refresh = reply.refreshToken ?? fields["refresh_token"], !refresh.isEmpty
        else { throw Failure.response }
        return DriveTokens(
            accessToken: reply.accessToken,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(TimeInterval(reply.expiresIn))
        )
    }

    private func post(_ path: String, _ fields: [String: String]) async throws -> Data {
        guard let url = URL(string: "https://oauth2.googleapis.com/\(path)") else {
            throw Failure.connection
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .data(using: .utf8)
        let data: Data
        let response: URLResponse
        do {
            try Task.checkCancellation()
            (data, response) = try await send(request)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw Failure.connection
        }
        guard let http = response as? HTTPURLResponse else { throw DriveError.notHTTP }
        guard http.statusCode == 200 else {
            struct Rejection: Decodable { let error: String }
            let rejection = try? JSONDecoder().decode(Rejection.self, from: data)
            if rejection?.error == "invalid_grant" { throw DriveError.signedOut }
            throw DriveError.http(status: http.statusCode)
        }
        return data
    }

    private static func nonce() -> String {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { base64URL(Data($0)) }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    enum Failure: LocalizedError, CustomStringConvertible {
        case connection, response

        var errorDescription: String? { description }

        var description: String {
            switch self {
            case .connection: "Could not reach Google. Check your connection and try again."
            case .response: "Google did not return usable Drive credentials. Sign in again."
            }
        }
    }
}
