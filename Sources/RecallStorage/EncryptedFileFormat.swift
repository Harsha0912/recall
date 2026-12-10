import CryptoKit
import Foundation

/// The on-disk layout of an encrypted media file.
///
///     header   "RCLM" | version (1 byte) | chunk size (4 bytes) | file ID (16 bytes)
///     chunk 0  nonce (12) | ciphertext | tag (16)
///     chunk 1  ...
///
/// The plaintext is cut into pieces of `chunkSize` bytes (the last one can be
/// shorter, or empty for an empty file). Each piece is sealed on its own with
/// AES-GCM and a fresh random nonce, so a large file never sits in memory.
///
/// Each seal also authenticates, without encrypting, the header plus the
/// chunk's index plus a "this is the last chunk" flag. So:
/// - moving chunks around fails (the index no longer matches),
/// - cutting the file short fails (the new last chunk was not sealed as last),
/// - pasting a chunk from another file fails (the file ID differs).
enum EncryptedFileFormat {
    static let magic = Data("RCLM".utf8)
    static let version: UInt8 = 1
    static let fileExtension = "enc"
    static let headerSize = 4 + 1 + 4 + 16
    static let nonceSize = 12
    static let tagSize = 16
    /// The largest chunk size we accept when reading, so a damaged header
    /// cannot make us allocate gigabytes.
    static let maximumChunkSize = 16 * 1024 * 1024

    /// A new header with a random file ID.
    static func makeHeader(chunkSize: Int) -> Data {
        var header = magic
        header.append(version)
        header.append(contentsOf: bigEndianBytes(UInt32(chunkSize)))
        header.append(contentsOf: SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) })
        return header
    }

    /// Checks a header read from disk and returns its chunk size.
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

    /// The bytes each chunk's seal authenticates.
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

/// Why an encrypted media file could not be written or read.
public enum EncryptedFileError: Error, Equatable, CustomStringConvertible {
    /// The file does not start with a Recall media header.
    case notEncryptedFile
    /// Made by a newer Recall that uses a format this build does not know.
    case unsupportedVersion(UInt8)
    /// The file is shorter than its chunks say, or ends in the middle of one.
    case truncated
    /// A chunk failed its check: wrong key, changed bytes, or chunks moved.
    case damaged
    /// A stored path points outside the media folder.
    case invalidPath(String)
    /// Media files exist but the key store has no media key for them.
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
