import CommonCrypto
import Foundation

struct PageScanner {
    static let pageSize = 4096
    static let reserve = 80
    static let saltSize = 16

    let key: Data

    func pagesContaining(_ needle: String, databaseURL: URL) throws -> (database: Int, wal: Int) {
        try pagesContaining(Data(needle.utf8), databaseURL: databaseURL)
    }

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

    func pageCounts(of needles: [String], databaseURL: URL) throws -> [Int] {
        let journal = URL(fileURLWithPath: databaseURL.path + "-wal")
        let all =
            pages(in: try Data(contentsOf: databaseURL), offset: 0, stride: Self.pageSize)
            + walFrames(in: (try? Data(contentsOf: journal)) ?? Data())
        var counts = needles.map { _ in 0 }
        for page in all {
            let plain = decrypt(page.page, pageNumber: page.number)
            for (index, needle) in needles.enumerated()
            where plain.range(of: Data(needle.utf8)) != nil {
                counts[index] += 1
            }
        }
        return counts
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
