import Accelerate
import Foundation

/// Turns a vector into the bytes stored in the `vector` column, and back.
///
/// Each number is stored as a 16-bit float (`Float16`) instead of a 32-bit
/// one. That halves the size of the file. A 16-bit float keeps about three
/// decimal digits, which is plenty to tell which saved text is closest to a
/// query.
enum VectorBlob {
    static func encode(_ vector: [Float]) -> Data {
        let halves = vector.map { Float16($0) }
        return halves.withUnsafeBytes { Data($0) }
    }

    /// Search decodes every stored vector, so this uses Accelerate's
    /// converter instead of a Swift loop. In a debug build the loop was
    /// thirty times slower.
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
