import Foundation

extension EncryptedFileStore {
    public func sealed(_ plaintext: Data) throws -> Data {
        let header = EncryptedFileFormat.makeHeader(chunkSize: chunkSize)
        var output = header
        var offset = plaintext.startIndex
        var index: UInt64 = 0
        repeat {
            let end = min(offset + chunkSize, plaintext.endIndex)
            output.append(
                try EncryptedFileFormat.seal(
                    plaintext.subdata(in: offset..<end),
                    key: key,
                    header: header,
                    index: index,
                    isFinal: end == plaintext.endIndex
                )
            )
            offset = end
            index += 1
        } while offset < plaintext.endIndex
        return output
    }

    public func opened(_ sealed: Data) throws -> Data {
        let bytes = Data(sealed)
        let headerSize = EncryptedFileFormat.headerSize
        guard bytes.count > headerSize else { throw EncryptedFileError.truncated }
        let header = bytes.subdata(in: 0..<headerSize)
        let plainChunkSize = try EncryptedFileFormat.chunkSize(fromHeader: header)
        let overhead = EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
        var plaintext = Data()
        var offset = headerSize
        var index: UInt64 = 0
        repeat {
            let end = min(offset + plainChunkSize + overhead, bytes.count)
            guard end - offset >= overhead else { throw EncryptedFileError.truncated }
            plaintext.append(
                try EncryptedFileFormat.open(
                    bytes.subdata(in: offset..<end),
                    key: key,
                    header: header,
                    index: index,
                    isFinal: end == bytes.count
                )
            )
            offset = end
            index += 1
        } while offset < bytes.count
        return plaintext
    }
}
