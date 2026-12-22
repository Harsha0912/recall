import Foundation

struct SearchIndexStructure: Equatable {
    struct Level: Equatable {
        var merging: Int
        var segments: [Int64]
    }

    var levels: [Level]

    var segments: Set<Int64> { Set(levels.flatMap(\.segments)) }

    var merges: [[Int64]] {
        levels.filter { $0.merging > 0 }.map { Array($0.segments.prefix($0.merging)) }
    }

    init(record: Data) throws {
        var reader = Reader(bytes: [UInt8](record), position: 4)
        let hasOrigins = reader.skip([0xFF, 0x00, 0x00, 0x01])
        let levelCount = try reader.count()
        let segmentCount = try reader.count()
        _ = try reader.varint()
        levels = []
        for _ in 0..<levelCount {
            let merging = try reader.count()
            let total = try reader.count()
            guard merging <= total else { throw Self.unreadable }
            var segments: [Int64] = []
            for _ in 0..<total {
                segments.append(Int64(try reader.count()))
                for _ in 0..<(hasOrigins ? 7 : 2) { _ = try reader.varint() }
            }
            levels.append(Level(merging: merging, segments: segments))
        }
        guard levels.reduce(0, { $0 + $1.segments.count }) == segmentCount, reader.isAtEnd else {
            throw Self.unreadable
        }
    }

    static let unreadable = StorageError.corruptRow("search index structure")

    private struct Reader {
        let bytes: [UInt8]
        var position: Int

        var isAtEnd: Bool { position == bytes.count }

        mutating func skip(_ marker: [UInt8]) -> Bool {
            guard position + marker.count <= bytes.count,
                Array(bytes[position..<position + marker.count]) == marker
            else { return false }
            position += marker.count
            return true
        }

        mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<9 {
                guard position < bytes.count else { throw SearchIndexStructure.unreadable }
                let byte = bytes[position]
                position += 1
                if index == 8 { return value << 8 | UInt64(byte) }
                value = value << 7 | UInt64(byte & 0x7F)
                if byte & 0x80 == 0 { return value }
            }
            return value
        }

        mutating func count() throws -> Int {
            let value = try varint()
            guard value <= 1 << 31 else { throw SearchIndexStructure.unreadable }
            return Int(value)
        }
    }
}
