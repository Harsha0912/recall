import CommonCrypto
import Foundation

/// Decrypts every page of a SQLCipher 4 database file and its `-wal` file
/// with the raw key, the way someone holding the key and a copy of the
/// files could, and searches the plain pages for some bytes.
///
/// This reads the files directly, not through SQL, so it also sees free
/// pages, old index segments and old page copies in the WAL.
///
/// SQLCipher 4 page layout with a raw key (https://www.zetetic.net/sqlcipher/design/):
/// AES-256-CBC with the key itself, a random IV per page stored in the
/// page's reserved tail (16 bytes IV, then 64 bytes HMAC-SHA512), and page 1
/// starting with the 16-byte salt, which stays plain. The WAL is a 32-byte
/// header, then frames of a 24-byte header plus one page
/// (https://www.sqlite.org/fileformat2.html#walformat).
struct PageScanner {
    static let pageSize = 4096
    static let reserve = 80
    static let saltSize = 16

    let key: Data

    /// How many pages of the database and of the WAL contain `needle`.
    func pagesContaining(_ needle: String, databaseURL: URL) throws -> (database: Int, wal: Int) {
        try pagesContaining(Data(needle.utf8), databaseURL: databaseURL)
    }

    /// How many pages of the database and of the WAL contain `bytes`.
    func pagesContaining(_ bytes: Data, databaseURL: URL) throws -> (database: Int, wal: Int) {
        let main = try Data(contentsOf: databaseURL)
        let databaseHits = pages(in: main, offset: 0, stride: Self.pageSize)
            .filter { decrypt($0.page, pageNumber: $0.number).range(of: bytes) != nil }
            .count
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let wal = (try? Data(contentsOf: walURL)) ?? Data()
        let walHits = walFrames(in: wal)
            .filter { decrypt($0.page, pageNumber: $0.number).range(of: bytes) != nil }
            .count
        return (databaseHits, walHits)
    }

    private func pages(in file: Data, offset: Int, stride: Int) -> [(number: UInt32, page: Data)] {
        var result: [(UInt32, Data)] = []
        var start = offset
        var number: UInt32 = 1
        while start + Self.pageSize <= file.count {
            let page = file.subdata(in: start..<(start + Self.pageSize))
            result.append((number, page))
            start += stride
            number += 1
        }
        return result
    }

    private func walFrames(in wal: Data) -> [(number: UInt32, page: Data)] {
        let frameSize = 24 + Self.pageSize
        var result: [(UInt32, Data)] = []
        var start = 32
        while start + frameSize <= wal.count {
            let header = wal.subdata(in: start..<(start + 4))
            let number = header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            result.append((number, wal.subdata(in: (start + 24)..<(start + frameSize))))
            start += frameSize
        }
        return result
    }

    /// The plain bytes of one page. Page 1 keeps its salt in the clear.
    private func decrypt(_ page: Data, pageNumber: UInt32) -> Data {
        let skip = pageNumber == 1 ? Self.saltSize : 0
        let encrypted = page.subdata(in: skip..<(Self.pageSize - Self.reserve))
        let ivStart = Self.pageSize - Self.reserve
        let iv = page.subdata(in: ivStart..<(ivStart + kCCBlockSizeAES128))
        var plain = Data(count: encrypted.count)
        var moved = 0
        let status = plain.withUnsafeMutableBytes { out in
            encrypted.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            input.baseAddress,
                            encrypted.count,
                            out.baseAddress,
                            out.count,
                            &moved
                        )
                    }
                }
            }
        }
        return status == kCCSuccess ? plain : Data()
    }
}
