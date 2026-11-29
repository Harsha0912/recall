import Accelerate

/// The little bit of vector math meaning search needs.
public enum VectorMath {
    /// The same direction with length 1. A vector of zeros stays zeros.
    ///
    /// With every stored vector at length 1, the dot product is the cosine
    /// similarity, so search can skip dividing by lengths.
    public static func normalized(_ vector: [Float]) -> [Float] {
        let length = sqrt(dot(vector, vector))
        guard length > 0 else { return vector }
        return vector.map { $0 / length }
    }

    /// Sum of the products of matching numbers. Accelerate's `vDSP_dotpr`
    /// uses the CPU's vector instructions, which matters when search compares
    /// one query with a hundred thousand saved vectors.
    public static func dot(_ first: [Float], _ second: [Float]) -> Float {
        precondition(first.count == second.count, "vectors of different lengths")
        var result: Float = 0
        vDSP_dotpr(first, 1, second, 1, &result, vDSP_Length(first.count))
        return result
    }
}
