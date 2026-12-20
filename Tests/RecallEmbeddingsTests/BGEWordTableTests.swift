import Accelerate
import Foundation
import Safetensors
import Testing

@testable import RecallEmbeddings

struct BGEWordTableTests {
    @available(macOS 26, *)
    @Test func wordOffsetsStartAfterTheHeaderAndSkipThePrecedingTensor() throws {
        let count = 30_522 * 384
        let end = (count + 1) * MemoryLayout<Float>.stride
        let header = Data(
            """
            {
                "prefix": {"dtype":"F32","shape":[1],"data_offsets":[0,4]},
                "embeddings.word_embeddings.weight": {
                    "dtype":"F32","shape":[30522,384],"data_offsets":[4,\(end)]
                }
            }
            """.utf8
        )
        var file = withUnsafeBytes(of: UInt64(header.count).littleEndian) { Data($0) }
        file.reserveCapacity(file.count + header.count + end)
        file.append(header)
        file.append([Float(1).nextUp, -1.5].withUnsafeBytes { Data($0) })
        file.count += (count - 2) * MemoryLayout<Float>.stride
        file.append(withUnsafeBytes(of: Float(2.5)) { Data($0) })

        let payload = try BGEGraph.payloadStart(in: file)
        let weights = try Safetensors.decode(file)
        let table = try BGEGraph.readWords(file, weights: weights, payload: payload)
        guard case .compact(let values) = table else {
            Issue.record("Only the preceding tensor needs full precision")
            return
        }
        #expect(values.count == count)
        #expect(values.first == -1.5)
        #expect(values.last == 2.5)
    }

    @available(macOS 26, *)
    @Test func rejectsInvalidAndOverflowingHeaderLengthsBeforeDecoding() throws {
        let short = Data(repeating: 0, count: 7)
        #expect(throws: Safetensors.Error.self) { try BGEGraph.payloadStart(in: short) }
        for length in [UInt64.max, UInt64(Int.max), 1] {
            let bytes = withUnsafeBytes(of: length.littleEndian) { Data($0) }
            #expect(throws: Safetensors.Error.self) { try BGEGraph.payloadStart(in: bytes) }
        }
        let valid = withUnsafeBytes(of: UInt64(3).littleEndian) { Data($0) } + Data([1, 2, 3])
        #expect(try BGEGraph.payloadStart(in: valid) == valid.count)
    }

    @available(macOS 26, *)
    @Test func unalignedBytesNarrowWithoutMakingTheFullTable() {
        let original: [Float] = [1, -1.5, 2, 4, 0, -0.0, 64, 128]
        let data = Data([7]) + original.withUnsafeBytes { Data($0) }
        let table = data.withUnsafeBytes { raw in
            BGEGraph.WordTable(UnsafeRawBufferPointer(rebasing: raw.dropFirst())) {
                Issue.record("Exact input should not load a full copy")
                return original
            }
        }
        #expect(original.indices.map { table[$0].bitPattern } == original.map(\.bitPattern))
    }

    @available(macOS 26, *)
    @Test func incompleteValueUsesOnlyTheOriginal() {
        let original: [Float] = [1, 2, 3, 4, 5]
        let table = original.withUnsafeBytes { raw in
            BGEGraph.WordTable(UnsafeRawBufferPointer(rebasing: raw.dropLast())) { original }
        }
        guard case .original(let loaded) = table else {
            Issue.record("A trailing partial value requires the original array")
            return
        }
        #expect(loaded == original)
    }

    @available(macOS 26, *)
    @Test func compactsExactWeightsIncludingSignedZerosAndHalfSubnormals() {
        let tiny = Float(Float16.leastNonzeroMagnitude)
        let values: [Float] = [0, -0.0, tiny, -tiny, 1, -1.5, 65_504, -65_504]
        let table = values.withUnsafeBytes { BGEGraph.WordTable($0) { values } }
        guard case .compact = table else {
            Issue.record("Exact weights should use half storage")
            return
        }
        #expect(values.indices.map { table[$0].bitPattern } == values.map(\.bitPattern))
    }

    @available(macOS 26, *)
    @Test func keepsEveryOriginalBitWhenOneWeightCannotBeStored() {
        let exceptions: [Float] = [
            Float(1).nextUp, .leastNonzeroMagnitude, 65_536, .infinity, -.infinity,
            Float(bitPattern: 0x7FC0_1234),
        ]
        for exception in exceptions {
            for position in [0, 3, 7, 31, 32, 1024] {
                var values = [Float](repeating: -0.0, count: 1025)
                values[position] = exception
                let table = values.withUnsafeBytes { BGEGraph.WordTable($0) { values } }
                guard case .original = table else {
                    Issue.record("Expected original weights for \(exception.bitPattern)")
                    continue
                }
                #expect(values.indices.map { table[$0].bitPattern } == values.map(\.bitPattern))
            }
        }
    }

    @available(macOS 26, *)
    @Test func allFiniteHalfValuesRoundTripExactly() {
        let values = (UInt16.min...UInt16.max).map { Float16(bitPattern: $0) }
            .filter(\.isFinite).map { Float($0) }
        let table = values.withUnsafeBytes { BGEGraph.WordTable($0) { values } }
        guard case .compact = table else {
            Issue.record("Every finite half value must fit")
            return
        }
        #expect(values.indices.allSatisfy { table[$0].bitPattern == values[$0].bitPattern })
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
            let table = values.withUnsafeBytes { BGEGraph.WordTable($0) { values } }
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
