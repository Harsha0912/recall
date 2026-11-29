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

    static func decode(_ data: Data) -> [Float] {
        let count = data.count / MemoryLayout<Float16>.size
        return data.withUnsafeBytes { bytes in
            let halves = bytes.bindMemory(to: Float16.self)
            return (0..<count).map { Float(halves[$0]) }
        }
    }
}
