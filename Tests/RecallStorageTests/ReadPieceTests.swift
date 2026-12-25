import Foundation
import Testing

@testable import RecallStorage

private struct ReadFailed: Error {}

private final class Leftover {}

private func bytes(_ count: Int) -> Data {
    Data((0..<count).map { UInt8($0 % 251) })
}

private func address(_ data: Data) -> UnsafeRawPointer? {
    data.withUnsafeBytes { $0.baseAddress }
}

@Suite struct ReadPieceTests {
    @Test func aCompleteFirstPieceIsNotCopied() throws {
        let whole = bytes(4_096)
        var asked: [Int] = []

        let piece = try EncryptedFileStore.read(upTo: whole.count) {
            asked.append($0)
            return whole
        }

        let read = try #require(piece)
        #expect(read == whole)
        #expect(address(read) == address(whole))
        #expect(asked == [4_096])
    }

    @Test(arguments: [[1, 99], [99, 1], [40, 40, 20], [50, 50]])
    func shortPiecesAreJoined(sizes: [Int]) throws {
        let whole = bytes(100)
        var asked: [Int] = []
        var offset = 0
        var left = sizes[...]

        let piece = try EncryptedFileStore.read(upTo: 100) { count in
            asked.append(count)
            guard let size = left.popFirst() else { return nil }
            defer { offset += size }
            return whole.subdata(in: offset..<(offset + size))
        }

        #expect(piece == whole)
        #expect(asked == sizes.indices.map { 100 - sizes[..<$0].reduce(0, +) })
    }

    @Test func everyReadLetsGoOfItsLeftovers() throws {
        var calls = 0
        var kept = 0
        weak var last: Leftover?

        let piece = try EncryptedFileStore.read(upTo: 100) { _ in
            if last != nil { kept += 1 }
            calls += 1
            let leftover = Leftover()
            last = leftover
            _ = Unmanaged.passRetained(leftover).autorelease()
            return bytes(25)
        }

        #expect(piece?.count == 100)
        #expect(calls == 4)
        #expect(kept == 0)
        #expect(last == nil)
    }

    @Test(arguments: [nil, Data()])
    func anEarlyEndGivesWhatWasRead(end: Data?) throws {
        let whole = bytes(60)
        var answers: [Data?] = [whole.prefix(35), whole.subdata(in: 35..<60), end]

        let piece = try EncryptedFileStore.read(upTo: 100) { _ in answers.removeFirst() }

        #expect(piece == whole)
        #expect(answers.isEmpty)
    }

    @Test(arguments: [nil, Data()])
    func nothingToReadIsNil(end: Data?) throws {
        #expect(try EncryptedFileStore.read(upTo: 100) { _ in end } == nil)
    }

    @Test(arguments: [0, 1])
    func aReadErrorIsPassedOn(piecesBefore: Int) throws {
        var calls = 0

        #expect(throws: ReadFailed.self) {
            _ = try EncryptedFileStore.read(upTo: 100) { _ in
                defer { calls += 1 }
                guard calls < piecesBefore else { throw ReadFailed() }
                return bytes(40)
            }
        }

        #expect(calls == piecesBefore + 1)
    }

    @Test(arguments: [0, 1, 999, 1_000, 1_001, 1_999, 2_000, 2_001])
    func aFileComesBackInTheSamePieces(size: Int) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-pieces-\(UUID().uuidString)")
        let whole = bytes(size)
        try whole.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        var pieces: [Data] = []
        while let piece = try EncryptedFileStore.read(upTo: 1_000, from: input) {
            pieces.append(piece)
        }

        let sizes = stride(from: 0, to: size, by: 1_000).map { min(1_000, size - $0) }
        #expect(pieces.map(\.count) == sizes)
        #expect(pieces.reduce(Data(), +) == whole)
        #expect(try EncryptedFileStore.read(upTo: 1_000, from: input) == nil)
    }
}
