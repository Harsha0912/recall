import CryptoKit
import Foundation

package enum SealedReadError: Error, Equatable, Sendable {
    case digestMismatch
}

extension EncryptedFileStore {
    package func read(_ relativePath: String, sealedSHA256 expected: Data) throws -> Data {
        let sealed = try Data(contentsOf: folder.url(for: relativePath))
        guard expected.count == SHA256.byteCount,
            Data(SHA256.hash(data: sealed)) == expected
        else { throw SealedReadError.digestMismatch }
        return try open(sealed: sealed)
    }

    func open(sealed: Data) throws -> Data {
        let headerSize = EncryptedFileFormat.headerSize
        guard sealed.count >= headerSize else { throw EncryptedFileError.truncated }
        let header = Data(sealed.prefix(headerSize))
        let plainChunkSize = try EncryptedFileFormat.chunkSize(fromHeader: header)
        let overhead = EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
        var plaintext = Data()
        var offset = sealed.startIndex + headerSize
        var index: UInt64 = 0
        repeat {
            let end = min(sealed.endIndex, offset + plainChunkSize + overhead)
            guard end - offset >= overhead else { throw EncryptedFileError.truncated }
            plaintext.append(
                try EncryptedFileFormat.open(
                    Data(sealed[offset..<end]),
                    key: key,
                    header: header,
                    index: index,
                    isFinal: end == sealed.endIndex
                )
            )
            offset = end
            index += 1
        } while offset < sealed.endIndex
        return plaintext
    }
}
