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
    private let turns = TurnLock()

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
        try await turns.whileHeld {
            try await self.embedOneAtATime(texts, as: purpose)
        }
    }

    public func maxTokens() async throws -> Int? {
        try await loadedModel().maxTokens
    }

    public func tokenCount(of text: String) async throws -> Int {
        try await loadedModel().tokenCount(of: text)
    }

    private func embedOneAtATime(_ texts: [String], as purpose: EmbeddingPurpose) async throws
        -> [[Float]]
    {
        let network = try await loadedModel()
        var vectors: [[Float]] = []
        for text in texts {
            let input = purpose == .query ? model.queryPrefix + text : text
            let tensor = try network.encode(input)
            let numbers = await tensor.cast(to: Float.self).shapedArray(of: Float.self).scalars
            vectors.append(VectorMath.normalized(numbers))
        }
        return vectors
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

@available(macOS 15.0, *)
private enum LoadedModel: Sendable {
    case model2Vec(Model2Vec.ModelBundle)
    case bert(Bert.ModelBundle, maxTokens: Int)

    static let cpuOnly = MLComputePolicy(.cpuOnly)

    static func load(_ kind: EmbeddingModel.Kind, from folder: URL) async throws -> LoadedModel {
        switch kind {
        case .model2Vec:
            return .model2Vec(try await Model2Vec.loadModelBundle(from: folder))
        case .bert:
            let config = try Bert.loadConfig(at: folder.appendingPathComponent("config.json"))
            let bundle = try await Bert.loadModelBundle(from: folder)
            return .bert(bundle, maxTokens: config.maxPositionEmbeddings)
        }
    }

    var maxTokens: Int? {
        switch self {
        case .model2Vec: nil
        case .bert(_, let maxTokens): maxTokens
        }
    }

    func encode(_ text: String) throws -> MLTensor {
        switch self {
        case .model2Vec(let bundle):
            return try bundle.encode(text, normalize: true, computePolicy: Self.cpuOnly)
        case .bert(let bundle, let maxTokens):
            let options = EncodeOptions(
                maxLength: maxTokens,
                postProcess: .clsTokenPool(normalize: false),
                computePolicy: Self.cpuOnly
            )
            return try bundle.encode(text, options: options)
        }
    }

    func tokenCount(of text: String) throws -> Int {
        switch self {
        case .model2Vec(let bundle):
            try bundle.tokenizer.tokenizeText(text, maxLength: nil, addSpecialTokens: false).count
        case .bert(let bundle, _):
            try bundle.tokenizer.tokenizeText(text, maxLength: nil).count
        }
    }
}
