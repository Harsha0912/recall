import Accelerate
import Foundation
import RecallTestSupport
import Safetensors
import Testing

@testable import RecallEmbeddings

struct ModelFileTests {
    private func file(_ header: String, _ payload: Data) -> Data {
        let head = Data(header.utf8)
        return withUnsafeBytes(of: UInt64(head.count).littleEndian) { Data($0) } + head + payload
    }

    private func floats(_ values: [Float]) -> Data {
        values.withUnsafeBytes { Data($0) }
    }

    private func pair(padding: Int) -> Data {
        file(
            #"{"first":{"dtype":"F32","shape":[1],"data_offsets":[0,4]},"#
                + #""second":{"dtype":"F32","shape":[2,2],"data_offsets":[4,20]}}"#
                + String(repeating: " ", count: padding),
            floats([9, 1, -1.5, .leastNonzeroMagnitude, Float(1).nextUp])
        )
    }

    private func aligned() -> Data {
        (0..<4).map(pair).first { (try? ModelFile.payloadStart(in: $0))?.isMultiple(of: 4) == true }
            ?? Data()
    }

    @Test func readsATensorWhereItIsAndKeepsEveryBit() throws {
        let url = temporaryFolder().appendingPathComponent("model.safetensors")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try aligned().write(to: url)
        let expected: [Float] = [1, -1.5, .leastNonzeroMagnitude, Float(1).nextUp]

        let model = try ModelFile(url)
        let mapped = try model.mapped("second", [2, 2])
        #expect(mapped.map(\.bitPattern) == expected.map(\.bitPattern))
        #expect(try model.values("second", [2, 2]).map(\.bitPattern) == expected.map(\.bitPattern))
        #expect(try model.values("first", [1]) == [9])

        try FileManager.default.removeItem(at: url)
        #expect(mapped.map(\.bitPattern) == expected.map(\.bitPattern))
        withExtendedLifetime(model) {}
    }

    @Test func refusesTheWrongShapeOrName() throws {
        let model = try ModelFile(aligned() as NSData)
        #expect(throws: Safetensors.Error.self) { try model.mapped("second", [4]) }
        #expect(throws: Safetensors.Error.self) { try model.mapped("second", [2, 3]) }
        #expect(throws: Safetensors.Error.self) { try model.mapped("missing", [1]) }
    }

    @Test(arguments: [("I32", 8), ("F32", 4), ("F32", 12)])
    func refusesTheWrongTypeOrLengthWithTheRightShape(type: String, bytes: Int) throws {
        let header = """
            {"table":{"dtype":"\(type)","shape":[2],"data_offsets":[0,\(bytes)]}}
            """
        let padding = String(repeating: " ", count: (4 - header.utf8.count % 4) % 4)
        let model = try ModelFile(file(header + padding, Data(count: bytes)) as NSData)
        #expect(throws: Safetensors.Error.self) { try model.mapped("table", [2]) }
    }

    @Test func refusesWeightsThatAreNotAlignedInsteadOfReadingThem() throws {
        let start = try ModelFile.payloadStart(in: aligned())
        let model = try ModelFile(
            pair(
                padding: (0..<4).first { padding in
                    (try? ModelFile.payloadStart(in: pair(padding: padding)))?.isMultiple(of: 4)
                        == false
                } ?? 0
            ) as NSData
        )
        #expect(start.isMultiple(of: 4))
        #expect(throws: Safetensors.Error.self) { try model.mapped("second", [2, 2]) }
    }

    @Test func refusesAFileThatEndsTooSoon() {
        #expect(throws: (any Error).self) {
            try ModelFile(aligned().dropLast(4) as NSData).mapped("second", [2, 2])
        }
    }

    @Test func rejectsInvalidAndOverflowingHeaderLengthsBeforeDecoding() throws {
        let short = Data(repeating: 0, count: 7)
        #expect(throws: Safetensors.Error.self) { try ModelFile.payloadStart(in: short) }
        for length in [UInt64.max, UInt64(Int.max), 1] {
            let bytes = withUnsafeBytes(of: length.littleEndian) { Data($0) }
            #expect(throws: Safetensors.Error.self) { try ModelFile.payloadStart(in: bytes) }
        }
        let valid = withUnsafeBytes(of: UInt64(3).littleEndian) { Data($0) } + Data([1, 2, 3])
        #expect(try ModelFile.payloadStart(in: valid) == valid.count)
    }

    @available(macOS 26, *)
    @Test func gathersRepeatedRowsInFloatOrderThroughPosition511() throws {
        var positions = [Float](repeating: -0.0, count: 512 * 384)
        positions[0] = 16_777_216
        positions[511 * 384 + 383] = 0.5
        var segment = [Float](repeating: -0.0, count: 2 * 384)
        segment[0] = -16_777_216
        segment[384] = 100
        let tokens: [Int32] = [1, 0] + Array(repeating: 1, count: 510)
        for last in [Float(1), Float(1).nextUp] {
            var values = [Float](repeating: -0.0, count: 2 * 384)
            values[383] = -2
            values[384] = 1
            values[767] = last
            try values.withUnsafeBufferPointer { rows in
                let table = BGEGraph.WordTable(values: rows)
                let input = try table.input(tokens, positions: positions, segment: segment)
                try #require(input.count == 512 * 384)
                #expect(input[0].bitPattern == Float(0).bitPattern)
                #expect(input[1].bitPattern == Float(-0.0).bitPattern)
                #expect(input[383].bitPattern == last.bitPattern)
                #expect(input[767] == -2)
                #expect(input[511 * 384 + 383].bitPattern == (last + 0.5).bitPattern)
                for invalid: [Int32] in [[], [-1], [2], tokens + [0]] {
                    #expect(throws: BNNSGraph.Error.self) {
                        try table.input(invalid, positions: positions, segment: segment)
                    }
                }
            }
        }
    }
}
