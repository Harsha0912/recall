import CoreML
import Embeddings
import Foundation
import Tokenizers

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

    public func knownWords(_ words: [String]) async throws -> Set<String>? {
        let network = try await loadedModel()
        return Set(try words.filter(network.knows))
    }

    private func embedOneAtATime(_ texts: [String], as purpose: EmbeddingPurpose) async throws
        -> [[Float]]
    {
        var network = try await loadedModel()
        var vectors: [[Float]] = []
        for text in texts {
            let input = purpose == .query ? model.queryPrefix + text : text
            let numbers: [Float]
            do {
                numbers = try await network.encode(input)
            } catch {
                guard case .compiledBGE = network else { throw error }
                let bundle = try await Bert.loadModelBundle(from: folder.url(for: model))
                network = .bert(bundle, maxTokens: 512)
                loaded = network
                numbers = try await network.encode(input)
            }
            vectors.append(VectorMath.normalized(numbers))
        }
        return vectors
    }

    private func loadedModel() async throws -> LoadedModel {
        if let loaded {
            return loaded
        }
        let modelURL = try await folder.download(model)
        let fresh = try await LoadedModel.load(model, from: modelURL)
        loaded = fresh
        return fresh
    }
}

@available(macOS 15.0, *)
private enum LoadedModel: Sendable {
    case model2Vec(Model2Vec.ModelBundle)
    case bert(Bert.ModelBundle, maxTokens: Int)
    case compiledBGE(any TextTokenizer, @Sendable ([Int32]) async throws -> [Float])

    static let cpuOnly = MLComputePolicy(.cpuOnly)

    static func load(_ model: EmbeddingModel, from folder: URL) async throws -> LoadedModel {
        switch model.kind {
        case .model2Vec:
            return .model2Vec(try await Model2Vec.loadModelBundle(from: folder))
        case .bert:
            let config = try Bert.loadConfig(at: folder.appendingPathComponent("config.json"))
            if #available(macOS 26, *), model == .bgeSmallEnglish,
                BGEGraph.supports(config), let graph = try? BGEGraph(folder: folder)
            {
                let tokenizer = try await AutoTokenizer.from(modelFolder: folder)
                return .compiledBGE(TokenizerWrapper(tokenizer)) { try await graph.encode($0) }
            }
            let bundle = try await Bert.loadModelBundle(from: folder)
            return .bert(bundle, maxTokens: config.maxPositionEmbeddings)
        }
    }

    var maxTokens: Int? {
        switch self {
        case .model2Vec: nil
        case .bert(_, let maxTokens): maxTokens
        case .compiledBGE: 512
        }
    }

    func encode(_ text: String) async throws -> [Float] {
        let tensor: MLTensor
        switch self {
        case .model2Vec(let bundle):
            tensor = try bundle.encode(text, normalize: true, computePolicy: Self.cpuOnly)
        case .bert(let bundle, let maxTokens):
            let options = EncodeOptions(
                maxLength: maxTokens,
                postProcess: .clsTokenPool(normalize: false),
                computePolicy: Self.cpuOnly
            )
            tensor = try bundle.encode(text, options: options)
        case .compiledBGE(let tokenizer, let encode):
            return try await encode(tokenizer.tokenizeText(text, maxLength: maxTokens))
        }
        return await tensor.cast(to: Float.self).shapedArray(of: Float.self).scalars
    }

    func knows(_ word: String) throws -> Bool {
        let tokenizer: any TextTokenizer =
            switch self {
            case .model2Vec(let bundle): bundle.tokenizer
            case .bert(let bundle, _): bundle.tokenizer
            case .compiledBGE(let tokenizer, _): tokenizer
            }
        return try tokenizer.tokenizeText(word, maxLength: nil, addSpecialTokens: false).count == 1
    }

    func tokenCount(of text: String) throws -> Int {
        switch self {
        case .model2Vec(let bundle):
            try bundle.tokenizer.tokenizeText(text, maxLength: nil, addSpecialTokens: false).count
        case .bert(let bundle, _):
            try bundle.tokenizer.tokenizeText(text, maxLength: nil).count
        case .compiledBGE(let tokenizer, _):
            try tokenizer.tokenizeText(text, maxLength: nil).count
        }
    }
}
