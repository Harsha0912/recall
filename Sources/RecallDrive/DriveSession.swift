import CryptoKit
import Foundation

public struct TokenVault: Sendable {
    public var read: @Sendable () throws -> String?
    public var save: @Sendable (String) throws -> Void
    public var remove: @Sendable () throws -> Void

    public init(
        read: @escaping @Sendable () throws -> String?,
        save: @escaping @Sendable (String) throws -> Void,
        remove: @escaping @Sendable () throws -> Void
    ) {
        self.read = read
        self.save = save
        self.remove = remove
    }
}

public actor DriveSession {
    static let earlyRefresh: TimeInterval = 60

    let client: GoogleClient
    let vault: TokenVault
    let transport: any DriveTransport
    let now: @Sendable () -> Date
    private var cached: (token: String, expires: Date)?
    private var generation = 0

    public init(
        client: GoogleClient,
        vault: TokenVault,
        transport: any DriveTransport = SessionTransport(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.vault = vault
        self.transport = transport
        self.now = now
    }

    public func isSignedIn() throws -> Bool {
        try vault.read() != nil
    }

    public func signInID() throws -> String? { try vault.read().map(Self.id) }

    private static func id(of refreshToken: String) -> String {
        SHA256.hash(data: Data("recall google sign-in \(refreshToken)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public func finishSignIn(
        _ signIn: GoogleSignIn,
        callback: URL,
        beforeSaving: @Sendable (String) throws -> Void = { _ in }
    ) async throws {
        let code = try signIn.code(fromCallback: callback)
        let tokens = try await send(try signIn.tokenRequest(code: code))
        guard let refresh = tokens.refreshToken else { throw SignInError.noRefreshToken }
        try beforeSaving(Self.id(of: refresh))
        generation += 1
        try vault.remove()
        try vault.save(refresh)
        remember(tokens)
    }

    public func accessToken() async throws -> String {
        if let cached, cached.expires > now() {
            return cached.token
        }
        guard let refresh = try vault.read() else { throw DriveError.signedOut }
        let started = generation
        let tokens: GoogleTokens
        do {
            tokens = try await send(
                try GoogleSignIn.refreshRequest(client: client, refreshToken: refresh)
            )
        } catch DriveError.signedOut {
            if generation == started {
                cached = nil
                try vault.remove()
            }
            throw DriveError.signedOut
        }
        if generation == started {
            remember(tokens)
        }
        return tokens.accessToken
    }

    public func refuse(_ token: String) {
        if cached?.token == token { cached = nil }
    }

    public nonisolated func driveClient() -> DriveClient {
        DriveClient(
            transport: transport,
            accessToken: { [self] in try await accessToken() },
            refused: { [self] in await refuse($0) }
        )
    }

    public func pinnedClient() -> DriveClient {
        DriveClient(
            transport: transport,
            accessToken: pinnedToken(),
            refused: { [self] in await refuse($0) }
        )
    }

    public func pinnedToken() -> DriveClient.TokenSource {
        let started = generation
        return { [self] in try await accessToken(whileStill: started) }
    }

    private func accessToken(whileStill started: Int) async throws -> String {
        guard generation == started else { throw DriveError.accountChanged }
        let token = try await accessToken()
        guard generation == started else { throw DriveError.accountChanged }
        return token
    }

    public func signOut() throws {
        generation += 1
        cached = nil
        try vault.remove()
    }

    private func remember(_ tokens: GoogleTokens) {
        let lifetime = TimeInterval(tokens.expiresIn) - Self.earlyRefresh
        cached = (tokens.accessToken, now().addingTimeInterval(lifetime))
    }

    private func send(_ request: URLRequest) async throws -> GoogleTokens {
        let (body, response) = try await transport.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 400 || status == 401,
            String(decoding: body, as: UTF8.self).contains("invalid_grant")
        {
            throw DriveError.signedOut
        }
        guard let status else { throw DriveError.notHTTP }
        guard (200..<300).contains(status) else { throw DriveError.http(status: status) }
        return try JSONDecoder().decode(GoogleTokens.self, from: body)
    }
}
