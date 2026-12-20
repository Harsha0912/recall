import Accelerate
import Embeddings
import Foundation
import Safetensors

@available(macOS 26, *)
actor BGEGraph {
    private typealias Tensor = BNNSGraph.Builder.Tensor<Float>

    private struct Stage {
        let context: BNNSGraph.Context
        let input: Int
    }

    private let positions: [Float]
    private let segment: [Float]
    private let words: WordTable
    private let stages: [Stage]

    static func supports(_ config: Bert.ModelConfig) -> Bool {
        config.modelType == "bert" && config.numHiddenLayers == 12
            && config.numAttentionHeads == 12 && config.hiddenSize == 384
            && config.intermediateSize == 1_536 && config.maxPositionEmbeddings == 512
            && config.typeVocabSize == 2 && config.vocabSize == 30_522
            && config.layerNormEps == 1e-12
    }

    init(folder: URL) throws {
        let file = try Data(
            contentsOf: folder.appendingPathComponent("model.safetensors"),
            options: .mappedIfSafe
        )
        let payload = try Self.payloadStart(in: file)
        let weights = try Safetensors.decode(file)
        positions = try Self.values(weights, "embeddings.position_embeddings.weight", [512, 384])
        segment = try Self.values(weights, "embeddings.token_type_embeddings.weight", [2, 384])
        words = try Self.readWords(file, weights: weights, payload: payload)
        stages = try (0..<12).map { layer in
            var failure: Error?
            let context = try BNNSGraph.makeContext(options: .init(useSingleThread: true)) {
                builder in
                do {
                    return [try Self.encoder(builder, weights: weights, layer: layer)]
                } catch {
                    failure = error
                    return [builder.constant(value: Float(0))]
                }
            }
            if let failure { throw failure }
            let input = context.argumentPosition(argument: "hidden")
            guard context.argumentCount() == 2, (0..<2).contains(input)
            else { throw BNNSGraph.Error.unableToCreateContext }
            return Stage(context: context, input: input)
        }
    }

    func encode(_ tokens: [Int32]) throws -> [Float] {
        let input = try words.input(tokens, positions: positions, segment: segment)
        var hidden = BNNSTensor.allocate(
            initializingFrom: input,
            shape: [tokens.count, 384],
            stride: [384, 1]
        )
        defer { hidden.deallocate() }
        for (index, stage) in stages.enumerated() {
            let output = BNNSTensor.allocateUninitialized(
                scalarType: Float.self,
                shape: [index == 11 ? 1 : tokens.count, 384],
                stride: [384, 1]
            )
            var arguments = stage.input == 0 ? [hidden, output] : [output, hidden]
            do {
                try stage.context.executeFunction(arguments: &arguments)
            } catch {
                output.deallocate()
                throw error
            }
            hidden.deallocate()
            hidden = output
        }
        let values = hidden.makeArray(of: Float.self)
        guard values.allSatisfy(\.isFinite), values.contains(where: { $0 != 0 }) else {
            throw BNNSGraph.Error.unableToExecute
        }
        return values
    }

    static func payloadStart(in file: Data) throws -> Int {
        guard file.count >= 8 else { throw Safetensors.Error.invalidHeaderSize }
        let length = file.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard length <= UInt64(file.count - 8) else { throw Safetensors.Error.invalidHeaderSize }
        return 8 + Int(length)
    }

    static func readWords(_ file: Data, weights: ParsedSafetensors, payload: Int) throws
        -> WordTable
    {
        let name = "embeddings.word_embeddings.weight"
        let tensor = try weights.tensorData(forKey: name)
        let bounds = tensor.dataOffsets
        guard tensor.dtype == .float32, tensor.shape == [30_522, 384],
            bounds.start >= 0, bounds.end >= bounds.start, bounds.end <= file.count - payload,
            bounds.end - bounds.start == 30_522 * 384 * MemoryLayout<Float>.stride
        else { throw Safetensors.Error.dataTypeMismatch }
        let range = (payload + bounds.start)..<(payload + bounds.end)
        return try file.withUnsafeBytes { raw in
            try WordTable(UnsafeRawBufferPointer(rebasing: raw[range])) {
                try weights.array(forKey: name)
            }
        }
    }

    enum WordTable {
        case compact([Float16])
        case original([Float])

        init(_ bytes: UnsafeRawBufferPointer, original: () throws -> [Float]) rethrows {
            if let values = Self.narrow(bytes) {
                self = .compact(values)
            } else {
                self = .original(try original())
            }
        }

        private static func narrow(_ source: UnsafeRawBufferPointer) -> [Float16]? {
            guard source.count.isMultiple(of: MemoryLayout<Float>.stride) else { return nil }
            let count = source.count / MemoryLayout<Float>.stride
            let halves = [Float16](unsafeUninitializedCapacity: count) { result, initialized in
                var changedBits: UInt32 = 0
                var maxMagnitudeBits: UInt32 = 0
                for i in 0..<count {
                    let value = source.loadUnaligned(
                        fromByteOffset: i * MemoryLayout<Float>.stride,
                        as: Float.self
                    )
                    let half = Float16(value)
                    maxMagnitudeBits = max(maxMagnitudeBits, value.magnitude.bitPattern)
                    changedBits |= Float(half).bitPattern ^ value.bitPattern
                    result[i] = half
                }
                if maxMagnitudeBits < Float.infinity.bitPattern && changedBits == 0 {
                    initialized = count
                }
            }
            return halves.count == count ? halves : nil
        }

        subscript(index: Int) -> Float {
            switch self {
            case .compact(let values): Float(values[index])
            case .original(let values): values[index]
            }
        }

        func input(_ tokens: [Int32], positions: [Float], segment: [Float]) throws -> [Float] {
            let count =
                switch self {
                case .compact(let values): values.count
                case .original(let values): values.count
                }
            guard (1...512).contains(tokens.count),
                tokens.allSatisfy({ (0..<(count / 384)).contains(Int($0)) })
            else { throw BNNSGraph.Error.unableToExecute }
            var input = [Float]()
            input.reserveCapacity(tokens.count * 384)
            for (index, token) in tokens.enumerated() {
                let start = Int(token) * 384
                for offset in 0..<384 {
                    input.append(
                        self[start + offset] + positions[index * 384 + offset] + segment[offset]
                    )
                }
            }
            return input
        }
    }

    private static func values(
        _ weights: ParsedSafetensors,
        _ name: String,
        _ shape: [Int]
    ) throws -> [Float] {
        let data = try weights.tensorData(forKey: name)
        guard data.shape == shape,
            data.dataOffsets.end - data.dataOffsets.start == shape.reduce(1, *) * 4
        else { throw Safetensors.Error.dataTypeMismatch }
        return try weights.array(forKey: name)
    }

    private static func encoder(
        _ builder: BNNSGraph.Builder,
        weights: ParsedSafetensors,
        layer: Int
    ) throws -> Tensor {
        func weight(_ name: String, _ shape: [Int]) throws -> Tensor {
            let values = try Self.values(weights, name, shape)
            return builder.constant(values: values, shape: shape)
        }

        func norm(_ input: Tensor, _ name: String) throws -> Tensor {
            try input.layerNorm(
                weight: weight(name + ".weight", [384]),
                bias: weight(name + ".bias", [384]),
                axes: [1],
                epsilon: 1e-12
            )
        }

        func dense(
            _ input: Tensor,
            _ name: String,
            from width: Int = 384,
            to size: Int = 384
        ) throws -> Tensor {
            try input.linear(
                weight: weight(name + ".weight", [size, width]),
                bias: weight(name + ".bias", [size])
            )
        }

        func heads(_ input: Tensor) -> Tensor {
            input.reshape(to: [-1, 12, 32]).transpose(axes: [1, 0, 2])
        }

        var hidden = builder.argument(name: "hidden", dataType: Float.self, shape: [-1, 384])
        if layer == 0 {
            hidden = try norm(hidden, "embeddings.LayerNorm")
        }
        let name = "encoder.layer.\(layer)."
        let attention = name + "attention."
        let residual = layer == 11 ? hidden[0..<1, 0...] : hidden
        let query = try heads(dense(residual, attention + "self.query"))
        let key = try heads(dense(hidden, attention + "self.key"))
        let value = try heads(dense(hidden, attention + "self.value"))
        let scores = query.matmul(other: key, transposeOther: true) * (1 / sqrt(Float(32)))
        let attended = scores.softmax(axis: 2).matmul(other: value)
            .transpose(axes: [1, 0, 2]).reshape(to: [-1, 384])
        let output = try norm(
            dense(attended, attention + "output.dense") + residual,
            attention + "output.LayerNorm"
        )
        let inner = try dense(output, name + "intermediate.dense", to: 1_536).gelu()
        return try norm(
            dense(inner, name + "output.dense", from: 1_536) + output,
            name + "output.LayerNorm"
        )
    }
}
