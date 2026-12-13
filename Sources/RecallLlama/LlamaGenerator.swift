import Foundation
import RecallDigest
import llama

public struct LlamaOutput: Equatable, Sendable {
    public var text: String
    public var promptTokens: Int
    public var generatedTokens: Int
    public var promptSeconds: Double
    public var generateSeconds: Double
    public var stoppedAtLimit: Bool
    public var trimmedCharacters: Int
}

public enum LlamaError: Error, Equatable, CustomStringConvertible {
    case cannotLoadModel(String)
    case cannotCreateContext
    case cannotTokenize
    case badGrammar
    case promptTooLong(tokens: Int, limit: Int)
    case decodeFailed(Int32)

    public var description: String {
        switch self {
        case .cannotLoadModel(let path): "llama.cpp could not load the model at \(path)."
        case .cannotCreateContext: "llama.cpp could not set up the model's memory."
        case .cannotTokenize: "llama.cpp could not split the prompt into tokens."
        case .badGrammar: "llama.cpp could not read the answer grammar."
        case .promptTooLong(let tokens, let limit):
            "The day's text is \(tokens) tokens, more than the \(limit) the model can read."
        case .decodeFailed(let code): "llama.cpp failed while reading or writing (code \(code))."
        }
    }
}

public final class LlamaGenerator {
    public let contextTokens: Int
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let batchSize: Int

    public init(modelFile: URL, contextTokens: Int, batchSize: Int = 512) throws {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1
        guard let model = llama_model_load_from_file(modelFile.path, modelParams) else {
            throw LlamaError.cannotLoadModel(modelFile.path)
        }
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(contextTokens)
        contextParams.n_batch = UInt32(batchSize)
        contextParams.n_ubatch = UInt32(batchSize)
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw LlamaError.cannotCreateContext
        }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_free(context)
            llama_model_free(model)
            throw LlamaError.cannotCreateContext
        }
        self.model = model
        self.context = context
        self.vocab = vocab
        self.contextTokens = Int(llama_n_ctx(context))
        self.batchSize = batchSize
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    public func promptTokens(system: String, user: String) throws -> [llama_token] {
        var tokens: [llama_token] = []
        for piece in DigestChat.pieces(system: system, user: user) {
            tokens += try tokenize(piece.text, special: piece.isTemplate)
        }
        return tokens
    }

    public func generate(
        system: String,
        user: String,
        maxTokens: Int,
        grammar: String?
    ) throws -> LlamaOutput {
        let limit = contextTokens - maxTokens - 8
        var content = user
        var tokens = try promptTokens(system: system, user: content)
        var tries = 0
        while tokens.count > limit, tries < 6, !content.isEmpty {
            let fraction = Double(limit) / Double(tokens.count) * 0.9
            content = DigestChat.shortened(content, keeping: fraction)
            tokens = try promptTokens(system: system, user: content)
            tries += 1
        }
        guard tokens.count <= limit else {
            throw LlamaError.promptTooLong(tokens: tokens.count, limit: limit)
        }
        llama_memory_clear(llama_get_memory(context), true)
        let sampler = try makeSampler(grammar: grammar)
        defer { llama_sampler_free(sampler) }
        let promptStart = Date()
        try decode(tokens, from: 0)
        let promptSeconds = Date().timeIntervalSince(promptStart)
        let generateStart = Date()
        var bytes: [UInt8] = []
        var generated = 0
        var position = tokens.count
        var stoppedAtLimit = true
        while generated < maxTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) {
                stoppedAtLimit = false
                break
            }
            bytes += piece(of: token)
            generated += 1
            try decode([token], from: position)
            position += 1
        }
        return LlamaOutput(
            text: String(decoding: bytes, as: UTF8.self),
            promptTokens: tokens.count,
            generatedTokens: generated,
            promptSeconds: promptSeconds,
            generateSeconds: Date().timeIntervalSince(generateStart),
            stoppedAtLimit: stoppedAtLimit,
            trimmedCharacters: tries == 0 ? 0 : max(1, user.count - content.count)
        )
    }

    private func makeSampler(grammar: String?) throws -> UnsafeMutablePointer<llama_sampler> {
        guard let chain = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaError.cannotCreateContext
        }
        if let grammar {
            guard let rules = llama_sampler_init_grammar(vocab, grammar, "root") else {
                llama_sampler_free(chain)
                throw LlamaError.badGrammar
            }
            llama_sampler_chain_add(chain, rules)
        }
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(20))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.8, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(0.3))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(42))
        return chain
    }

    private func tokenize(_ text: String, special: Bool) throws -> [llama_token] {
        let utf8 = Array(text.utf8CString.dropLast())
        var tokens = [llama_token](repeating: 0, count: utf8.count + 8)
        let count = utf8.withUnsafeBufferPointer { text in
            llama_tokenize(
                vocab,
                text.baseAddress,
                Int32(text.count),
                &tokens,
                Int32(tokens.count),
                false,
                special
            )
        }
        guard count >= 0 else { throw LlamaError.cannotTokenize }
        return Array(tokens.prefix(Int(count)))
    }

    private func piece(of token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(Int(max(0, count))).map { UInt8(bitPattern: $0) }
    }

    private func decode(_ tokens: [llama_token], from start: Int) throws {
        guard let batch = llama_batch_ext_init(context) else {
            throw LlamaError.decodeFailed(-100)
        }
        defer { llama_batch_ext_free(batch) }
        var offset = 0
        while offset < tokens.count {
            llama_batch_ext_clear(batch)
            let end = min(tokens.count, offset + batchSize)
            for index in offset..<end {
                let slot = llama_batch_ext_add_token(batch, 0, tokens[index])
                guard slot >= 0 else { throw LlamaError.decodeFailed(slot) }
                var position = llama_pos(start + index)
                _ = llama_batch_ext_set_pos(batch, slot, &position)
                if index == tokens.count - 1 {
                    _ = llama_batch_ext_set_output_logits(batch, slot, true)
                }
            }
            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard status == 0 else { throw LlamaError.decodeFailed(status) }
            offset = end
        }
    }
}
