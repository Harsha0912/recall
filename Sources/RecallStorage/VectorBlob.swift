import Accelerate
import Foundation

enum VectorBlob {
    static func encode(_ vector: [Float]) -> Data {
        let halves = vector.map { Float16($0) }
        return halves.withUnsafeBytes { Data($0) }
    }

    static func decode(_ data: Data) -> [Float] {
        var floats = [Float](repeating: 0, count: data.count / MemoryLayout<Float16>.size)
        data.withUnsafeBytes { convert($0, into: &floats) }
        return floats
    }

    static func convert(_ halves: UnsafeRawBufferPointer, into floats: inout [Float]) {
        let count = floats.count
        floats.withUnsafeMutableBytes { output in
            var source = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: halves.baseAddress),
                height: 1,
                width: vImagePixelCount(count),
                rowBytes: halves.count
            )
            var destination = vImage_Buffer(
                data: output.baseAddress,
                height: 1,
                width: vImagePixelCount(count),
                rowBytes: output.count
            )
            _ = vImageConvert_Planar16FtoPlanarF(&source, &destination, 0)
        }
    }
}

final class VectorScratch {
    private var halves: [Float16] = []
    private(set) var values: [Float] = []

    func load(_ statement: Statement, at column: Int32) {
        statement.withBytes(at: column) { bytes in
            let count = bytes.count / MemoryLayout<Float16>.size
            if count != values.count {
                halves = [Float16](repeating: 0, count: count)
                values = [Float](repeating: 0, count: count)
            }
            halves.withUnsafeMutableBytes { copy in
                copy.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes.prefix(copy.count)))
            }
            halves.withUnsafeBytes { VectorBlob.convert($0, into: &values) }
        }
    }
}
