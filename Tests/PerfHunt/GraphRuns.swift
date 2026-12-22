import Accelerate
import CryptoKit
import Darwin
import Embeddings
import Foundation
import Safetensors

@testable import RecallEmbeddings

@available(macOS 26, *)
final class GraphVariant {
    typealias Tensor = BNNSGraph.Builder.Tensor<Float>

    struct Stage {
        let context: BNNSGraph.Context
        let input: Int
        let output: Int
        let weights: [(Int, BNNSTensor)]
    }

    let file: Data
    let positions: [Float]
    let segment: [Float]
    let wordStart: Int
    let compact: BGEGraph.WordTable?
    var stages: [Stage] = []

    static let dense: [(String, Int, Int)] = [
        ("attention.self.query", 384, 384), ("attention.self.key", 384, 384),
        ("attention.self.value", 384, 384), ("attention.output.dense", 384, 384),
        ("intermediate.dense", 384, 1_536), ("output.dense", 1_536, 384),
    ]

    init(folder: URL, mapsWords: Bool, mapsLayers: Bool, small: Bool) throws {
        let source = folder.appendingPathComponent("model.safetensors")
        var file = try Data(contentsOf: source, options: .alwaysMapped)
        var payload = try BGEGraph.payloadStart(in: file)
        say("graph payload_offset \(payload) mod4 \(payload % 4) mod64 \(payload % 64)")
        let weights = try Safetensors.decode(file)
        if mapsLayers, payload % 4 != 0 {
            let copy = try scratch("aligned").appendingPathComponent("weights")
            try file.subdata(in: payload..<file.count).write(to: copy)
            file = try Data(contentsOf: copy, options: .alwaysMapped)
            payload = 0
        }
        self.file = file
        positions = try weights.array(forKey: "embeddings.position_embeddings.weight")
        segment = try weights.array(forKey: "embeddings.token_type_embeddings.weight")
        wordStart =
            payload + (try weights.tensorData(forKey: "embeddings.word_embeddings.weight")).dataOffsets.start
        if mapsWords {
            compact = nil
        } else {
            let original = try Data(contentsOf: source, options: .alwaysMapped)
            compact = try BGEGraph.readWords(
                original, weights: weights, payload: BGEGraph.payloadStart(in: original)
            )
        }
        let base = file.withUnsafeBytes { $0.baseAddress! }
        for layer in 0..<12 {
            var failure: Error?
            let options = BNNSGraph.CompileOptions(
                useSingleThread: true,
                optimizationPreference: small ? .internalRepresentationSize : .performance
            )
            let context = try BNNSGraph.makeContext(options: options) { builder in
                do {
                    return [try Self.encoder(builder, weights, layer: layer, mapped: mapsLayers)]
                } catch {
                    failure = error
                    return [builder.constant(value: Float(0))]
                }
            }
            if let failure { throw failure }
            let count = context.argumentCount()
            let input = context.argumentPosition(argument: "hidden")
            var used = [input]
            var tensors: [(Int, BNNSTensor)] = []
            if mapsLayers {
                for (name, from, to) in Self.dense {
                    let key = "encoder.layer.\(layer).\(name).weight"
                    let start = payload + (try weights.tensorData(forKey: key)).dataOffsets.start
                    let place = context.argumentPosition(argument: Self.label(name))
                    used.append(place)
                    let bytes = UnsafeMutableRawBufferPointer(
                        start: UnsafeMutableRawPointer(mutating: base + start), count: from * to * 4
                    )
                    tensors.append(
                        (place, BNNSTensor(data: bytes, shape: [to, from], stride: [from, 1], dataType: .float))
                    )
                }
            }
            let left = Set(0..<count).subtracting(used)
            guard left.count == 1, let output = left.first else {
                say("graph arguments \(count) \(context.argumentNames())")
                throw BNNSGraph.Error.unableToCreateContext
            }
            stages.append(Stage(context: context, input: input, output: output, weights: tensors))
        }
    }

    static func label(_ name: String) -> String { name.replacingOccurrences(of: ".", with: "_") }

    func encode(_ tokens: [Int32]) throws -> [Float] {
        let first: [Float]
        if let compact {
            first = try compact.input(tokens, positions: positions, segment: segment)
        } else {
            first = file.withUnsafeBytes { raw in
                var input = [Float]()
                input.reserveCapacity(tokens.count * 384)
                for (index, token) in tokens.enumerated() {
                    let start = wordStart + Int(token) * 384 * 4
                    for offset in 0..<384 {
                        let word = raw.loadUnaligned(fromByteOffset: start + offset * 4, as: Float.self)
                        input.append(word + positions[index * 384 + offset] + segment[offset])
                    }
                }
                return input
            }
        }
        var hidden = BNNSTensor.allocate(
            initializingFrom: first, shape: [tokens.count, 384], stride: [384, 1]
        )
        defer { hidden.deallocate() }
        for (index, stage) in stages.enumerated() {
            let output = BNNSTensor.allocateUninitialized(
                scalarType: Float.self, shape: [index == 11 ? 1 : tokens.count, 384], stride: [384, 1]
            )
            var arguments = Array(repeating: hidden, count: 2 + stage.weights.count)
            arguments[stage.output] = output
            for (place, tensor) in stage.weights { arguments[place] = tensor }
            try stage.context.executeFunction(arguments: &arguments)
            hidden.deallocate()
            hidden = output
        }
        return hidden.makeArray(of: Float.self)
    }

    static func encoder(
        _ builder: BNNSGraph.Builder, _ weights: ParsedSafetensors, layer: Int, mapped: Bool
    ) throws -> Tensor {
        let name = "encoder.layer.\(layer)."
        func constant(_ key: String, _ shape: [Int]) throws -> Tensor {
            let values: [Float] = try weights.array(forKey: key)
            return builder.constant(values: values, shape: shape)
        }
        func norm(_ input: Tensor, _ key: String) throws -> Tensor {
            try input.layerNorm(
                weight: constant(key + ".weight", [384]), bias: constant(key + ".bias", [384]),
                axes: [1], epsilon: 1e-12
            )
        }
        func dense(_ input: Tensor, _ index: Int) throws -> Tensor {
            let (part, from, to) = Self.dense[index]
            let bias = try constant(name + part + ".bias", [to])
            if mapped {
                let weight = builder.argument(name: label(part), dataType: Float.self, shape: [to, from])
                return input.linear(weight: weight, bias: bias)
            }
            return input.linear(weight: try constant(name + part + ".weight", [to, from]), bias: bias)
        }
        func heads(_ input: Tensor) -> Tensor {
            input.reshape(to: [-1, 12, 32]).transpose(axes: [1, 0, 2])
        }
        var hidden = builder.argument(name: "hidden", dataType: Float.self, shape: [-1, 384])
        if layer == 0 { hidden = try norm(hidden, "embeddings.LayerNorm") }
        let residual = layer == 11 ? hidden[0..<1, 0...] : hidden
        let query = try heads(dense(residual, 0))
        let key = try heads(dense(hidden, 1))
        let value = try heads(dense(hidden, 2))
        let scores = query.matmul(other: key, transposeOther: true) * (1 / sqrt(Float(32)))
        let attended = scores.softmax(axis: 2).matmul(other: value)
            .transpose(axes: [1, 0, 2]).reshape(to: [-1, 384])
        let output = try norm(dense(attended, 3) + residual, name + "attention.output.LayerNorm")
        let inner = try dense(output, 4).gelu()
        return try norm(dense(inner, 5) + output, name + "output.LayerNorm")
    }
}

@available(macOS 26, *)
enum GraphRuns {
    static func tokens(_ count: Int, _ random: inout Seeded) -> [Int32] {
        [101] + (0..<(count - 2)).map { _ in Int32(1_000 + random.next() % 29_000) } + [102]
    }

    static func resident() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    static func run(_ name: String) async throws {
        let model = EmbeddingModel.bgeSmallEnglish
        let folder = try await ModelFolder.standard().download(model)
        if name == "fetch" { return try halves(folder) }
        let base = Usage.of()
        let watch = PeakWatch()
        let start = Date()
        let shipped = name == "shipped" ? try BGEGraph(folder: folder) : nil
        let variant =
            name == "shipped"
            ? nil
            : try GraphVariant(
                folder: folder, mapsWords: name != "copy" && name != "small",
                mapsLayers: name == "mapped", small: name == "small"
            )
        let load = Date().timeIntervalSince(start) * 1_000
        let loaded = Usage.of()
        let loadPeak = watch.take()
        var random = Seeded(state: 11)
        var output: [Float] = []
        var lines: [String] = []
        var first = 0.0
        for count in [16, 64, 300, 512] {
            var each: [Double] = []
            let cpu = Usage.of().cpu
            for _ in 0..<40 {
                let list = tokens(count, &random)
                let begin = Date()
                let vector: [Float]
                if let shipped { vector = try await shipped.encode(list) } else { vector = try variant!.encode(list) }
                each.append(Date().timeIntervalSince(begin) * 1_000)
                output += VectorMath.normalized(vector)
            }
            if count == 16 { first = each[0] }
            lines.append("t\(count)_ms \(f(each.sorted()[20], 2)) t\(count)_cpu_ms \(f((Usage.of().cpu - cpu) * 1_000 / 40, 2))")
        }
        let used = Usage.of()
        let runPeak = watch.take()
        watch.stop()
        let digest = output.withUnsafeBytes { SHA256.hash(data: $0) }.prefix(5)
            .map { String(format: "%02x", $0) }.joined()
        say(
            "graph \(name): base_MB \(f(base.footprint)) loaded_MB \(f(loaded.footprint)) load_peak_MB \(f(loadPeak)) "
                + "used_MB \(f(used.footprint)) run_peak_MB \(f(runPeak)) resident_MB \(f(resident())) "
                + "load_ms \(f(load, 0)) load_cpu_ms \(f((loaded.cpu - base.cpu) * 1_000, 0)) first_ms \(f(first, 1)) "
                + lines.joined(separator: " ") + " vectors \(digest) \(try difference(output, name))"
        )
    }

    static func difference(_ output: [Float], _ name: String) throws -> String {
        let root = ProcessInfo.processInfo.environment["PERF_DIR"] ?? NSTemporaryDirectory()
        let file = URL(fileURLWithPath: root).appendingPathComponent("graph-shipped.bin")
        guard FileManager.default.fileExists(atPath: file.path) else {
            if name == "shipped" { try output.withUnsafeBytes { Data($0) }.write(to: file) }
            return "reference"
        }
        let reference = try Data(contentsOf: file).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let worst = zip(output, reference).map { abs($0 - $1) }.max() ?? 0
        var closest: Float = 1
        for start in stride(from: 0, to: output.count, by: 384) {
            closest = min(
                closest,
                VectorMath.dot(Array(output[start..<start + 384]), Array(reference[start..<start + 384]))
            )
        }
        return "worst_difference \(worst) lowest_match \(closest)"
    }

    static func halves(_ folder: URL) throws {
        let file = try Data(
            contentsOf: folder.appendingPathComponent("model.safetensors"), options: .alwaysMapped
        )
        let weights = try Safetensors.decode(file)
        var exact = 0
        var all = 0
        for layer in 0..<12 {
            for (name, _, _) in GraphVariant.dense {
                let values: [Float] = try weights.array(forKey: "encoder.layer.\(layer).\(name).weight")
                all += 1
                exact += values.allSatisfy { Float(Float16($0)) == $0 } ? 1 : 0
            }
        }
        say("graph layer weights that fit half precision exactly: \(exact) of \(all)")
    }
}
