import CryptoKit
import Foundation
import RecallDrive
import RecallKeychain
import Security

protocol DriveCredentials: Sendable {
    func read() throws -> String?
    func save(_ token: String) throws
    func remove() throws
}

struct DriveKeychain: DriveCredentials {
    let service: String
    let account: String

    init(clientID: String, directory: URL, base: String = KeychainKeyStore.defaultService) {
        service = base + ".drive.oauth"
        let value = clientID + "\u{0}" + directory.standardizedFileURL.path
        account = SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: account, kSecAttrSynchronizable: false,
        ]
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
            let token = String(data: data, encoding: .utf8), !token.isEmpty
        else { throw DriveSessionError.keychain }
        return token
    }

    func save(_ token: String) throws {
        guard !token.isEmpty else { throw DriveError.signedOut }
        let values: [CFString: Any] = [
            kSecValueData: Data(token.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DriveSessionError.keychain }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DriveSessionError.keychain
        }
    }
}

enum DriveSessionError: Error {
    case keychain
    case accountChanged
    case setup
}

actor DriveSession {
    private let credentials: any DriveCredentials
    private let refresh: @Sendable (String) async throws -> DriveTokens
    private var generation = UUID()
    private var cached: DriveTokens?

    init(
        credentials: any DriveCredentials,
        refresh: @escaping @Sendable (String) async throws -> DriveTokens
    ) {
        self.credentials = credentials
        self.refresh = refresh
    }

    func connect(_ tokens: DriveTokens) throws {
        try Task.checkCancellation()
        try credentials.save(tokens.refreshToken)
        cached = tokens
        generation = UUID()
    }

    func accessToken() async throws -> String {
        try Task.checkCancellation()
        if let cached, cached.expiresAt.timeIntervalSinceNow > 90 { return cached.accessToken }
        guard let token = try credentials.read() else { throw DriveError.signedOut }
        let before = generation
        let next = try await refresh(token)
        try Task.checkCancellation()
        guard before == generation else { throw DriveError.signedOut }
        if token != next.refreshToken { try credentials.save(next.refreshToken) }
        cached = next
        return next.accessToken
    }

    func disconnect() throws -> String? {
        generation = UUID()
        cached = nil
        let previous = try credentials.read()
        try credentials.remove()
        return previous
    }
}
