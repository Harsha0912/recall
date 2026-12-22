import Accelerate
import Embeddings
import Foundation

@available(macOS 26, *)
actor BGEGraph {
    private typealias Tensor = BNNSGraph.Builder.Tensor<Float>

    private struct Stage {
        let context: BNNSGraph.Context
        let input: Int
        let output: Int
        let weights: [(place: Int, tensor: BNNSTensor)]
    }

    private struct Dense {
        let name: String
        let from: Int
        let to: Int

        var argument: String { name.replacingOccurrences(of: ".", with: "_") }
        var shape: [Int] { [to, from] }
    }

    private static let query = Dense(name: "attention.self.query", from: 384, to: 384)
    private static let key = Dense(name: "attention.self.key", from: 384, to: 384)
    private static let value = Dense(name: "attention.self.value", from: 384, to: 384)
    private static let attended = Dense(name: "attention.output.dense", from: 384, to: 384)
    private static let widened = Dense(name: "intermediate.dense", from: 384, to: 1_536)
    private static let narrowed = Dense(name: "output.dense", from: 1_536, to: 384)

    static let fewestTokensForMappedLayers = 4

    private static func mapped(in layer: Int) -> [Dense] {
        layer == 11
            ? [key, value, widened, narrowed]
            : [query, key, value, attended, widened, narrowed]
    }

    private let file: ModelFile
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

    init(folder: URL, copiesLayers: Bool = false) throws {
        let file = try ModelFile(folder.appendingPathComponent("model.safetensors"))
        self.file = file
        positions = try file.values("embeddings.position_embeddings.weight", [512, 384])
        segment = try file.values("embeddings.token_type_embeddings.weight", [2, 384])
        words = WordTable(
            values: try file.mapped("embeddings.word_embeddings.weight", [30_522, 384])
        )
        stages = try (0..<12).map {
            try Self.stage(file, layer: $0, mapped: copiesLayers ? [] : Self.mapped(in: $0))
        }
    }

    private static func stage(_ file: ModelFile, layer: Int, mapped: [Dense]) throws -> Stage {
        let names = Set(mapped.map(\.name))
        var failure: Error?
        let context = try BNNSGraph.makeContext(options: .init(useSingleThread: true)) { builder in
            do {
                return [try encoder(builder, file: file, layer: layer, mapped: names)]
            } catch {
                failure = error
                return [builder.constant(value: Float(0))]
            }
        }
        if let failure { throw failure }
        let input = context.argumentPosition(argument: "hidden")
        let weights = try mapped.map { dense in
            let values = try file.mapped("encoder.layer.\(layer).\(dense.name).weight", dense.shape)
            return (
                place: context.argumentPosition(argument: dense.argument),
                tensor: BNNSTensor(
                    data: UnsafeMutableRawBufferPointer(
                        mutating: UnsafeRawBufferPointer(values)
                    ),
                    shape: dense.shape,
                    stride: [dense.from, 1],
                    dataType: .float
                )
            )
        }
        let named = Set(weights.map(\.place) + [input])
        let unnamed = Set(0..<context.argumentCount()).subtracting(named)
        guard named.count == mapped.count + 1, unnamed.count == 1, let output = unnamed.first,
            context.argumentCount() == mapped.count + 2
        else { throw BNNSGraph.Error.unableToCreateContext }
        return Stage(context: context, input: input, output: output, weights: weights)
    }

    func encode(_ tokens: [Int32]) throws -> [Float] {
        let input = try words.input(tokens, positions: positions, segment: segment)
        var hidden = BNNSTensor.allocate(
            initializingFrom: input,
            shape: [tokens.count, 384],
            stride: [384, 1]
        )
        defer { hidden.deallocate() }
        for index in 0..<12 {
            let stage =
                tokens.count < Self.fewestTokensForMappedLayers
                ? try Self.stage(file, layer: index, mapped: []) : stages[index]
            let output = BNNSTensor.allocateUninitialized(
                scalarType: Float.self,
                shape: [index == 11 ? 1 : tokens.count, 384],
                stride: [384, 1]
            )
            var arguments = Array(repeating: hidden, count: stage.weights.count + 2)
            arguments[stage.output] = output
            for weight in stage.weights {
                arguments[weight.place] = weight.tensor
            }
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

    struct WordTable {
        let values: UnsafeBufferPointer<Float>

        func input(_ tokens: [Int32], positions: [Float], segment: [Float]) throws -> [Float] {
            guard (1...512).contains(tokens.count),
                tokens.allSatisfy({ (0..<(values.count / 384)).contains(Int($0)) })
            else { throw BNNSGraph.Error.unableToExecute }
            var input = [Float]()
            input.reserveCapacity(tokens.count * 384)
            for (index, token) in tokens.enumerated() {
                let start = Int(token) * 384
                for offset in 0..<384 {
                    input.append(
                        values[start + offset] + positions[index * 384 + offset] + segment[offset]
                    )
                }
            }
            return input
        }
    }

    private static func encoder(
        _ builder: BNNSGraph.Builder,
        file: ModelFile,
        layer: Int,
        mapped: Set<String>
    ) throws -> Tensor {
        let name = "encoder.layer.\(layer)."

        func weight(_ name: String, _ shape: [Int]) throws -> Tensor {
            builder.constant(values: try file.values(name, shape), shape: shape)
        }

        func norm(_ input: Tensor, _ name: String) throws -> Tensor {
            try input.layerNorm(
                weight: weight(name + ".weight", [384]),
                bias: weight(name + ".bias", [384]),
                axes: [1],
                epsilon: 1e-12
            )
        }

        func dense(_ input: Tensor, _ dense: Dense) throws -> Tensor {
            let table = name + dense.name
            return try input.linear(
                weight: mapped.contains(dense.name)
                    ? builder.argument(
                        name: dense.argument,
                        dataType: Float.self,
                        shape: dense.shape
                    )
                    : weight(table + ".weight", dense.shape),
                bias: weight(table + ".bias", [dense.to])
            )
        }

        func heads(_ input: Tensor) -> Tensor {
            input.reshape(to: [-1, 12, 32]).transpose(axes: [1, 0, 2])
        }

        var hidden = builder.argument(name: "hidden", dataType: Float.self, shape: [-1, 384])
        if layer == 0 {
            hidden = try norm(hidden, "embeddings.LayerNorm")
        }
        let residual = layer == 11 ? hidden[0..<1, 0...] : hidden
        let query = try heads(dense(residual, Self.query))
        let key = try heads(dense(hidden, Self.key))
        let value = try heads(dense(hidden, Self.value))
        let scores = query.matmul(other: key, transposeOther: true) * (1 / sqrt(Float(32)))
        let attended = scores.softmax(axis: 2).matmul(other: value)
            .transpose(axes: [1, 0, 2]).reshape(to: [-1, 384])
        let output = try norm(
            dense(attended, Self.attended) + residual,
            name + "attention.output.LayerNorm"
        )
        let inner = try dense(output, Self.widened).gelu()
        return try norm(
            dense(inner, Self.narrowed) + output,
            name + "output.LayerNorm"
        )
    }
}
