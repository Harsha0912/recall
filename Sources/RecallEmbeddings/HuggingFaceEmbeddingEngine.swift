import CoreML
import Embeddings
import Foundation

/// The real engine: runs one of the models in `EmbeddingModel` with the
/// swift-embeddings library, which builds the network on CoreML's
/// `MLTensor`.
///
/// `prepare()` downloads the model the first time and loads it. Everything
/// runs on the CPU. The GPU was three times faster for the BERT model but
/// held over 3 GB of memory, which is too much for a background job (see
/// DECISIONS.md).
///
/// `MLTensor` needs macOS 15. On macOS 14, `EmbeddingEngines` returns no
/// engine and search stays keyword only.
@available(macOS 15.0, *)
public actor HuggingFaceEmbeddingEngine: EmbeddingEngine {
    public nonisolated let model: EmbeddingModel
    private let folder: ModelFolder
    private var loaded: LoadedModel?

    public nonisolated var modelID: String { model.id }
    public nonisolated var dimensions: Int { model.dimensions }
    public nonisolated var maxCharacters: Int { model.maxCharacters }

    public init(model: EmbeddingModel, folder: ModelFolder) {
        self.model = model
        self.folder = folder
    }

    public func prepare() async throws {
        _ = try await loadedModel()
    }

    public func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        let inputs = purpose == .query ? texts.map { model.queryPrefix + $0 } : texts
        let tensor = try await loadedModel().encode(inputs)
        let matrix = await tensor.cast(to: Float.self).shapedArray(of: Float.self)
        let width = matrix.shape.last ?? 0
        let numbers = matrix.scalars
        return stride(from: 0, to: numbers.count, by: width).map { start in
            VectorMath.normalized(Array(numbers[start..<start + width]))
        }
    }

    private func loadedModel() async throws -> LoadedModel {
        if let loaded {
            return loaded
        }
        let modelURL = try await folder.download(model)
        let fresh = try await LoadedModel.load(model.kind, from: modelURL)
        loaded = fresh
        return fresh
    }
}

/// The loaded network, one case per `EmbeddingModel.Kind`.
@available(macOS 15.0, *)
private enum LoadedModel: Sendable {
    case model2Vec(Model2Vec.ModelBundle)
    case bert(Bert.ModelBundle)

    static let cpuOnly = MLComputePolicy(.cpuOnly)

    static func load(_ kind: EmbeddingModel.Kind, from folder: URL) async throws -> LoadedModel {
        switch kind {
        case .model2Vec: .model2Vec(try await Model2Vec.loadModelBundle(from: folder))
        case .bert: .bert(try await Bert.loadModelBundle(from: folder))
        }
    }

    func encode(_ texts: [String]) throws -> MLTensor {
        switch self {
        case .model2Vec(let bundle):
            return try bundle.batchEncode(texts, normalize: true, computePolicy: Self.cpuOnly)
        case .bert(let bundle):
            // BGE reads the first ([CLS]) token's output as the sentence
            // vector. We normalize afterwards, like every engine.
            let options = EncodeOptions(
                maxLength: 512,
                postProcess: .clsTokenPool(normalize: false),
                computePolicy: Self.cpuOnly
            )
            return try bundle.batchEncode(texts, options: options)
        }
    }
}
