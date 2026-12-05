import Foundation

public struct DigestWorkerRequest: Codable, Equatable, Sendable {
    public var system: String?
    public var user: String?
    public var maxTokens: Int?

    public static let prepare = DigestWorkerRequest()

    public static func generate(system: String, user: String, maxTokens: Int) -> Self {
        DigestWorkerRequest(system: system, user: user, maxTokens: maxTokens)
    }
}

public struct DigestGeneration: Codable, Equatable, Sendable {
    public var text: String
    public var promptTokens: Int
    public var generatedTokens: Int
    public var promptSeconds: Double
    public var generateSeconds: Double
    public var trimmedCharacters: Int

    public init(
        text: String,
        promptTokens: Int = 0,
        generatedTokens: Int = 0,
        promptSeconds: Double = 0,
        generateSeconds: Double = 0,
        trimmedCharacters: Int = 0
    ) {
        self.text = text
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.promptSeconds = promptSeconds
        self.generateSeconds = generateSeconds
        self.trimmedCharacters = trimmedCharacters
    }
}

public struct DigestWorkerReply: Codable, Equatable, Sendable {
    public var ready: Bool?
    public var model: String?
    public var generation: DigestGeneration?
    public var error: String?

    public static func isReady(model: String) -> Self {
        DigestWorkerReply(ready: true, model: model)
    }

    public static func generated(_ generation: DigestGeneration) -> Self {
        DigestWorkerReply(generation: generation)
    }

    public static func failed(_ message: String) -> Self {
        DigestWorkerReply(error: message)
    }
}

enum DigestWorkerLine {
    static func encode<Message: Encodable>(_ message: Message) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    static func decode<Message: Decodable>(_ type: Message.Type, from line: String) throws
        -> Message
    {
        try JSONDecoder().decode(type, from: Data(line.utf8))
    }
}
