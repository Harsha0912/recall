import CryptoKit
import Foundation

public struct RecoveryKeys: Equatable, Sendable {
    static let magic = Data("RCLK".utf8)
    static let version: UInt8 = 1
    static let fingerprintBytes = 16
    static let saltBytes = 32
    static let sealedBytes = 12 + 2 * DatabaseKey.byteCount + 16
    static let headerBytes = magic.count + 1 + fingerprintBytes + saltBytes
    static let lockedBytes = headerBytes + sealedBytes + SHA256.byteCount
    private static let purpose = Data("recall recovery keys 1".utf8)
    private static let fingerprintPurpose = Data("recall recovery keys fingerprint 1".utf8)

    public let database: Data
    public let media: Data

    public init(database: Data, media: Data) throws {
        for key in [database, media] where key.count != DatabaseKey.byteCount {
            throw StorageError.badKeyLength(key.count)
        }
        self.database = Data(database)
        self.media = Data(media)
    }

    public init(from keyStore: KeyStore) throws {
        guard let database = try keyStore.readKey(named: .database) else {
            throw RecoveryKeysError.missingKey(.database)
        }
        guard let media = try keyStore.readKey(named: .media) else {
            throw RecoveryKeysError.missingKey(.media)
        }
        try self.init(database: database, media: media)
    }

    public var fingerprint: Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: database + media),
            info: Self.fingerprintPurpose,
            outputByteCount: Self.fingerprintBytes
        ).withUnsafeBytes { Data($0) }
    }

    public func locked(with code: RecoveryCode) throws -> Data {
        let salt = SymmetricKey(size: .init(bitCount: Self.saltBytes * 8))
            .withUnsafeBytes { Data($0) }
        let header = Self.magic + Data([Self.version]) + fingerprint + salt
        let box = try AES.GCM.seal(
            database + media,
            using: Self.lock(for: code, salt: salt),
            nonce: AES.GCM.Nonce(),
            authenticating: header
        )
        guard let sealed = box.combined else { throw RecoveryKeysError.damaged }
        let body = header + sealed
        return body + Data(SHA256.hash(data: body))
    }

    public init(unlocking data: Data, with code: RecoveryCode) throws {
        let header = try Self.header(of: data)
        let salt = Data(header.suffix(Self.saltBytes))
        let opened: Data
        do {
            let box = try AES.GCM.SealedBox(
                combined: Data(data.dropFirst(Self.headerBytes).prefix(Self.sealedBytes))
            )
            opened = try AES.GCM.open(
                box,
                using: Self.lock(for: code, salt: salt),
                authenticating: header
            )
        } catch {
            throw RecoveryKeysError.wrongCode
        }
        try self.init(
            database: opened.prefix(DatabaseKey.byteCount),
            media: opened.dropFirst(DatabaseKey.byteCount)
        )
        guard fingerprint == Self.fingerprint(in: header) else { throw RecoveryKeysError.damaged }
    }

    public static func fingerprint(ofLocked data: Data) throws -> Data {
        fingerprint(in: try header(of: data))
    }

    private static func fingerprint(in header: Data) -> Data {
        Data(header.dropFirst(magic.count + 1).prefix(fingerprintBytes))
    }

    private static func header(of data: Data) throws -> Data {
        let bytes = Data(data)
        guard bytes.count > magic.count, bytes.prefix(magic.count) == magic else {
            throw RecoveryKeysError.notRecoveryKeys
        }
        guard bytes.count > magic.count + SHA256.byteCount,
            Data(SHA256.hash(data: bytes.dropLast(SHA256.byteCount)))
                == bytes.suffix(SHA256.byteCount)
        else { throw RecoveryKeysError.damaged }
        let version = bytes[magic.count]
        guard version == Self.version else { throw RecoveryKeysError.unsupportedVersion(version) }
        guard bytes.count == lockedBytes else { throw RecoveryKeysError.damaged }
        return bytes.prefix(headerBytes)
    }

    private static func lock(for code: RecoveryCode, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: code.secret),
            salt: salt,
            info: purpose,
            outputByteCount: 32
        )
    }
}

extension RecoveryKeys: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RecoveryKeys(hidden)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum RecoveryKeysError: Error, Equatable, Sendable, CustomStringConvertible {
    case missingKey(KeyName)
    case notRecoveryKeys
    case unsupportedVersion(UInt8)
    case damaged
    case wrongCode

    public var description: String {
        switch self {
        case .missingKey(let name):
            "The Keychain has no \"\(name.rawValue)\" to protect with a recovery code."
        case .notRecoveryKeys: "This is not a Recall recovery key file."
        case .unsupportedVersion(let version):
            "This recovery key file is version \(version). Update Recall to open it."
        case .damaged: "The recovery key file is damaged or cut short."
        case .wrongCode: "This recovery code does not open this backup."
        }
    }
}
