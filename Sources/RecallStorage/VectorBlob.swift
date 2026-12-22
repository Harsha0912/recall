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

struct VectorPage {
    private var halves: [Float16] = []
    private var counts: [Int] = []
    private var floats: [Float] = []

    mutating func removeAll() {
        halves.removeAll(keepingCapacity: true)
        counts.removeAll(keepingCapacity: true)
    }

    mutating func append(_ statement: Statement, at column: Int32) {
        statement.withBytes(at: column) { bytes in
            let count = bytes.count / MemoryLayout<Float16>.size
            let start = halves.count
            halves.append(contentsOf: repeatElement(0, count: count))
            counts.append(count)
            halves.withUnsafeMutableBytes { copy in
                let size = MemoryLayout<Float16>.size
                UnsafeMutableRawBufferPointer(rebasing: copy[(start * size)...])
                    .copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[..<(count * size)]))
            }
        }
    }

    mutating func forEach(_ body: ([Float]) -> Void) {
        var start = 0
        for count in counts {
            if floats.count != count { floats = [Float](repeating: 0, count: count) }
            halves[start..<(start + count)].withUnsafeBytes {
                VectorBlob.convert($0, into: &floats)
            }
            body(floats)
            start += count
        }
    }
}
