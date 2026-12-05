import Accelerate
import Foundation

enum VectorBlob {
    static func encode(_ vector: [Float]) -> Data {
        let halves = vector.map { Float16($0) }
        return halves.withUnsafeBytes { Data($0) }
    }

    static func decode(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float16>.size
        var floats = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { halves in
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
        return floats
    }
}
