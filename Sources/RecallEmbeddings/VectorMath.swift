import Accelerate

public enum VectorMath {
    public static func normalized(_ vector: [Float]) -> [Float] {
        let length = sqrt(dot(vector, vector))
        guard length > 0 else { return vector }
        return vector.map { $0 / length }
    }

    public static func dot(_ first: [Float], _ second: [Float]) -> Float {
        precondition(first.count == second.count, "vectors of different lengths")
        var result: Float = 0
        vDSP_dotpr(first, 1, second, 1, &result, vDSP_Length(first.count))
        return result
    }
}
