import CryptoKit
import Foundation

enum EncryptedFileFormat {
    static let magic = Data("RCLM".utf8)
    static let version: UInt8 = 1
    static let fileExtension = "enc"

    static func isEncrypted(_ path: String) -> Bool {
        (path as NSString).pathExtension == fileExtension
    }

    static let headerSize = 4 + 1 + 4 + 16
    static let nonceSize = 12
    static let tagSize = 16
    static let maximumChunkSize = 16 * 1024 * 1024

    static func makeHeader(chunkSize: Int) -> Data {
        var header = magic
        header.append(version)
        header.append(contentsOf: bigEndianBytes(UInt32(chunkSize)))
        header.append(contentsOf: SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) })
        return header
    }

    static func chunkSize(fromHeader header: Data) throws -> Int {
        let bytes = [UInt8](header)
        guard bytes.count == headerSize, Data(bytes[0..<4]) == magic else {
            throw EncryptedFileError.notEncryptedFile
        }
        guard bytes[4] == version else {
            throw EncryptedFileError.unsupportedVersion(bytes[4])
        }
        let size = bytes[5..<9].reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= maximumChunkSize else {
            throw EncryptedFileError.notEncryptedFile
        }
        return size
    }

    static func authenticatedData(header: Data, index: UInt64, isFinal: Bool) -> Data {
        var data = header
        data.append(contentsOf: bigEndianBytes(index))
        data.append(isFinal ? 1 : 0)
        return data
    }

    static func seal(
        _ plaintext: Data,
        key: SymmetricKey,
        header: Data,
        index: UInt64,
        isFinal: Bool
    ) throws -> Data {
        let extra = authenticatedData(header: header, index: index, isFinal: isFinal)
        let box = try AES.GCM.seal(
            plaintext,
            using: key,
            nonce: AES.GCM.Nonce(),
            authenticating: extra
        )
        guard let combined = box.combined else { throw EncryptedFileError.damaged }
        return combined
    }

    static func open(
        _ record: Data,
        key: SymmetricKey,
        header: Data,
        index: UInt64,
        isFinal: Bool
    ) throws -> Data {
        let extra = authenticatedData(header: header, index: index, isFinal: isFinal)
        do {
            let box = try AES.GCM.SealedBox(combined: record)
            return try AES.GCM.open(box, using: key, authenticating: extra)
        } catch {
            throw EncryptedFileError.damaged
        }
    }

    private static func bigEndianBytes<Number: FixedWidthInteger>(_ value: Number) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }
}

public enum EncryptedFileError: Error, Equatable, CustomStringConvertible {
    case notEncryptedFile
    case unsupportedVersion(UInt8)
    case truncated
    case damaged
    case invalidPath(String)
    case keyMissingForExistingMedia(path: String)

    public var description: String {
        switch self {
        case .notEncryptedFile: "This is not a Recall media file."
        case .unsupportedVersion(let version): "Unknown media file version \(version)."
        case .truncated: "The media file is cut short."
        case .damaged: "The media file is damaged or was encrypted with a different key."
        case .invalidPath(let path): "Refusing a media path outside the media folder: \(path)"
        case .keyMissingForExistingMedia(let path):
            "\(path) holds media files, but the Keychain has no \"Recall media key\" for them."
        }
    }
}
