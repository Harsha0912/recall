import Foundation

public struct DigestPrompt: Codable, Equatable, Sendable {
    public var system: String
    public var user: String
    public var maxTokens: Int
    public var grammar: String?

    public init(system: String, user: String, maxTokens: Int, grammar: String? = nil) {
        self.system = system
        self.user = user
        self.maxTokens = maxTokens
        self.grammar = grammar
    }
}

public struct DigestGeneration: Codable, Equatable, Sendable {
    public var text: String
    public var promptTokens: Int
    public var generatedTokens: Int
    public var loadSeconds: Double
    public var promptSeconds: Double
    public var generateSeconds: Double
    public var stoppedAtLimit: Bool
    public var trimmedCharacters: Int

    public init(
        text: String,
        promptTokens: Int = 0,
        generatedTokens: Int = 0,
        loadSeconds: Double = 0,
        promptSeconds: Double = 0,
        generateSeconds: Double = 0,
        stoppedAtLimit: Bool = false,
        trimmedCharacters: Int = 0
    ) {
        self.text = text
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.loadSeconds = loadSeconds
        self.promptSeconds = promptSeconds
        self.generateSeconds = generateSeconds
        self.stoppedAtLimit = stoppedAtLimit
        self.trimmedCharacters = trimmedCharacters
    }
}

public struct DigestWorkerReply: Codable, Equatable, Sendable {
    public var generation: DigestGeneration?
    public var error: String?

    public init(generation: DigestGeneration? = nil, error: String? = nil) {
        self.generation = generation
        self.error = error
    }
}

public enum DigestWorkerLine {
    public static func encode<Message: Encodable>(_ message: Message) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(message), as: UTF8.self)
            .replacingOccurrences(of: "\u{85}", with: "\\u0085", options: .literal)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028", options: .literal)
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029", options: .literal)
    }

    public static func decode<Message: Decodable>(_ type: Message.Type, from line: String) throws
        -> Message
    {
        try JSONDecoder().decode(type, from: Data(line.utf8))
    }
}
