import Accelerate
import Foundation

struct CompactVectors {
    struct Query {
        var codes: [Int8]
        var scale: Float
        var length: Float
        var error: Float
    }

    let dimensions: Int
    private(set) var count = 0
    private var codes: [Int8] = []
    private var scales: [Float] = []
    private var lengths: [Float] = []
    private var missed: [Float] = []
    private var scratch: [Float]

    init(dimensions: Int) {
        self.dimensions = dimensions
        scratch = [Float](repeating: 0, count: dimensions)
    }

    static func bytes(count: Int, dimensions: Int) -> Int { count * (dimensions + 12) }

    mutating func reserve(_ count: Int) {
        codes.reserveCapacity(count * dimensions)
        scales.reserveCapacity(count)
        lengths.reserveCapacity(count)
        missed.reserveCapacity(count)
    }

    mutating func append(_ vector: [Float]) {
        count += 1
        let start = codes.count
        codes.append(contentsOf: repeatElement(0, count: dimensions))
        guard vector.count == dimensions else {
            scales.append(0)
            lengths.append(-1)
            missed.append(0)
            return
        }
        let (scale, length) = Self.measure(vector)
        scales.append(scale)
        lengths.append(length)
        guard scale > 0, scale.isFinite, length.isFinite else {
            missed.append(0)
            return
        }
        codes.withUnsafeMutableBufferPointer { output in
            guard let base = output.baseAddress else { return }
            Self.encode(vector, scale: scale, scratch: &scratch, into: base + start)
        }
        missed.append(codes.withUnsafeBufferPointer { Self.missed(vector, $0, start, scale) })
    }

    static func query(_ vector: [Float]) -> Query? {
        let (scale, length) = measure(vector)
        guard scale > 0, scale.isFinite, length.isFinite else { return nil }
        var codes = [Int8](repeating: 0, count: vector.count)
        var scratch = vector
        codes.withUnsafeMutableBufferPointer { output in
            guard let base = output.baseAddress else { return }
            encode(vector, scale: scale, scratch: &scratch, into: base)
        }
        return Query(
            codes: codes,
            scale: scale,
            length: length,
            error: codes.withUnsafeBufferPointer { missed(vector, $0, 0, scale) }
        )
    }

    func bounds(_ query: Query) -> (scores: [Float], errors: [Float]) {
        var scores = [Float](repeating: -.infinity, count: count)
        var errors = [Float](repeating: 0, count: count)
        guard query.codes.count == dimensions else { return (scores, errors) }
        codes.withUnsafeBufferPointer { stored in
            query.codes.withUnsafeBufferPointer { wanted in
                guard let stored = stored.baseAddress, let wanted = wanted.baseAddress else {
                    return
                }
                for index in 0..<count {
                    let length = lengths[index]
                    if length < 0 { continue }
                    guard length.isFinite, scales[index].isFinite else {
                        scores[index] = 0
                        errors[index] = .infinity
                        continue
                    }
                    let sum = Self.dot(stored + index * dimensions, wanted, dimensions)
                    scores[index] = Float(sum) * scales[index] * query.scale
                    errors[index] =
                        (query.length + query.error)
                        * (missed[index] + 1e-5)
                        + length * (query.error + 1e-5)
                }
            }
        }
        return (scores, errors)
    }

    private static func measure(_ vector: [Float]) -> (scale: Float, length: Float) {
        var largest: Float = 0
        var squares: Float = 0
        vDSP_maxmgv(vector, 1, &largest, vDSP_Length(vector.count))
        vDSP_svesq(vector, 1, &squares, vDSP_Length(vector.count))
        guard squares.isFinite else { return (.infinity, .infinity) }
        return (largest / 127, squares.squareRoot())
    }

    private static func missed(
        _ vector: [Float],
        _ codes: UnsafeBufferPointer<Int8>,
        _ start: Int,
        _ scale: Float
    ) -> Float {
        var squares: Float = 0
        for index in vector.indices {
            let gap = vector[index] - Float(codes[start + index]) * scale
            squares += gap * gap
        }
        return squares.squareRoot()
    }

    private static func encode(
        _ vector: [Float],
        scale: Float,
        scratch: inout [Float],
        into output: UnsafeMutablePointer<Int8>
    ) {
        var factor = 1 / scale
        vDSP_vsmul(vector, 1, &factor, &scratch, 1, vDSP_Length(vector.count))
        vDSP_vfixr8(scratch, 1, output, 1, vDSP_Length(vector.count))
    }

    private static func dot(
        _ left: UnsafePointer<Int8>,
        _ right: UnsafePointer<Int8>,
        _ count: Int
    ) -> Int32 {
        var sum: Int32 = 0
        for index in 0..<count {
            sum &+= Int32(left[index]) &* Int32(right[index])
        }
        return sum
    }
}
