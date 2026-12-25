import CryptoKit
import Foundation
import Testing

@testable import RecallStorage

private struct SourceFailed: Error {}

private typealias Source = (Int) throws -> Data?

private func earlierRead(upTo count: Int, next: Source) throws -> Data? {
    var result = Data()
    while result.count < count {
        guard let more = try next(count - result.count), !more.isEmpty else { break }
        result.append(more)
    }
    return result.isEmpty ? nil : result
}

private func earlierRead(upTo count: Int, from handle: FileHandle) throws -> Data? {
    try earlierRead(upTo: count) { try handle.read(upToCount: $0) }
}

private func earlierRead(_ path: String, in store: EncryptedFileStore) throws -> Data {
    var plaintext = Data()
    let url = try store.folder.url(for: path)
    let fileSize = try EncryptedFileStore.size(of: url)
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    let headerSize = EncryptedFileFormat.headerSize
    let header = try earlierRead(upTo: headerSize, from: input) ?? Data()
    let chunkSize = try EncryptedFileFormat.chunkSize(fromHeader: header)
    let overhead = EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
    var offset = headerSize
    var index: UInt64 = 0
    repeat {
        guard let record = try earlierRead(upTo: chunkSize + overhead, from: input),
            record.count >= overhead
        else { throw EncryptedFileError.truncated }
        offset += record.count
        plaintext.append(
            try EncryptedFileFormat.open(
                record,
                key: store.key,
                header: header,
                index: index,
                isFinal: offset == fileSize
            )
        )
        index += 1
    } while offset < fileSize
    return plaintext
}

private struct Outcome: Equatable {
    var pieces: [Data] = []
    var firstIndexes: [Int] = []
    var places: [UInt64] = []
    var asked: [Int] = []
    var error: String?
}

private func failure(_ error: any Error) -> String {
    if let known = error as? EncryptedFileError { return "\(known)" }
    let general = error as NSError
    let cause = general.userInfo[NSUnderlyingErrorKey] as? NSError
    return "\(general.domain) \(general.code) \(cause?.domain ?? "-") \(cause?.code ?? 0)"
}

private func bytes(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) })
}

private enum Step {
    case give(Int), empty, end, fail
}

@Suite struct ReadPieceComparisonTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-compare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func outcome(
        of url: URL,
        writing: Bool = false,
        read: (FileHandle) throws -> Data?
    ) throws -> Outcome {
        let input = try writing ? FileHandle(forWritingTo: url) : FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var result = Outcome()
        do {
            while let piece = try read(input) {
                result.pieces.append(piece)
                result.firstIndexes.append(piece.startIndex)
                result.places.append(try input.offset())
            }
        } catch {
            result.error = failure(error)
        }
        return result
    }

    private func outcome(of steps: [Step], read: (Source) throws -> Data?) -> Outcome {
        let whole = bytes(5_000)
        var left = steps[...]
        var offset = 0
        var result = Outcome()
        let source: Source = { count in
            result.asked.append(count)
            switch left.popFirst() {
            case .give(let size):
                let given = min(size, count)
                defer { offset += given }
                return whole.subdata(in: offset..<(offset + given))
            case .empty: return Data()
            case .fail: throw SourceFailed()
            case .end, nil: return nil
            }
        }
        do {
            while let piece = try read(source) {
                result.pieces.append(piece)
                result.firstIndexes.append(piece.startIndex)
            }
        } catch {
            result.error = failure(error)
        }
        return result
    }

    @Test(arguments: [0, 1, 999, 1_000, 1_001, 1_999, 2_000, 2_001, 4_500])
    func filesOfEverySizeReadTheSame(size: Int) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("made-up")
        try bytes(size).write(to: url)

        let earlier = try outcome(of: url) { try earlierRead(upTo: 1_000, from: $0) }
        let now = try outcome(of: url) { try EncryptedFileStore.read(upTo: 1_000, from: $0) }

        #expect(now == earlier)
        #expect(now.error == nil)
        #expect(now.pieces.reduce(Data(), +) == bytes(size))
    }

    @Test func aRealReadErrorIsTheSame() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("made-up")
        try bytes(3_000).write(to: url)

        let earlier = try outcome(of: url, writing: true) {
            try earlierRead(upTo: 1_000, from: $0)
        }
        let now = try outcome(of: url, writing: true) {
            try EncryptedFileStore.read(upTo: 1_000, from: $0)
        }

        #expect(now == earlier)
        #expect(now.error != nil)
        #expect(now.pieces.isEmpty)
    }

    @Test func shortReadsEarlyEndsAndErrorsAreTheSame() {
        let scripts: [[Step]] = [
            [], [.empty], [.end], [.fail],
            [.give(1_000)], [.give(1_000), .give(1_000), .end], [.give(1_000), .empty],
            [.give(1_000), .fail], [.give(1), .give(999)], [.give(999), .give(1), .give(1_000)],
            [.give(400), .give(400), .give(400), .give(400)], [.give(400), .empty, .give(600)],
            [.give(400), .end, .give(600)], [.give(400), .fail, .give(600)],
            [.give(1_000), .give(1), .fail], [.give(1_000), .give(300), .empty, .give(700)],
            Array(repeating: .give(1), count: 1_001), Array(repeating: .give(7), count: 400),
        ]
        for (number, steps) in scripts.enumerated() {
            let earlier = outcome(of: steps) { try earlierRead(upTo: 1_000, next: $0) }
            let now = outcome(of: steps) { try EncryptedFileStore.read(upTo: 1_000, next: $0) }
            #expect(now == earlier, "script \(number)")
        }
    }

    @Test(arguments: [0, 1, 999, 1_000, 1_001, 3_500])
    func cutAndDamagedRecordingsAreTheSame(size: Int) throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let store = try EncryptedFileStore(dataDirectory: folder, key: key, chunkSize: 1_000)
        let path = try store.write(
            bytes(size),
            kind: .audio,
            startedAt: Date(timeIntervalSince1970: 1_760_000_000),
            fileExtension: "m4a"
        )
        let url = try store.folder.url(for: path)
        let whole = try Data(contentsOf: url)
        let header = EncryptedFileFormat.headerSize
        let record = 1_000 + EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize

        func compare(_ content: Data, _ what: String) throws -> Result<Data, EncryptedFileError> {
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: content)
            try handle.close()
            let earlier = Result { try earlierRead(path, in: store) }
                .mapError { $0 as? EncryptedFileError ?? .invalidPath("\($0)") }
            let now = Result { try store.read(path) }
                .mapError { $0 as? EncryptedFileError ?? .invalidPath("\($0)") }
            #expect(now == earlier, "\(what)")
            return now
        }

        #expect(try compare(whole, "whole") == .success(bytes(size)))
        let cuts = [0, 1, header - 1, header, header + 1, header + 27, header + 28, header + 29]
            + [header + record - 1, header + record, header + record + 1, whole.count - 1]
        for cut in Set(cuts) where cut < whole.count {
            let cutFile = try compare(whole.prefix(cut), "cut at \(cut)")
            #expect(throws: EncryptedFileError.self, "cut at \(cut)") { try cutFile.get() }
        }
        let places = [0, 4, 6, 12, header, header + 12, header + record, whole.count - 1]
        for place in Set(places) where place < whole.count {
            var damaged = whole
            damaged[place] ^= 0xFF
            let damagedFile = try compare(damaged, "damaged at \(place)")
            #expect(throws: EncryptedFileError.self, "damaged at \(place)") {
                try damagedFile.get()
            }
        }
        let longer = try compare(whole + bytes(50), "longer")
        #expect(throws: EncryptedFileError.self) { try longer.get() }
    }
}
