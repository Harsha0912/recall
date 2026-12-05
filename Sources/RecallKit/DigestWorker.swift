import Foundation

public protocol DigestTextGenerator: Sendable {
    func prepare() async throws -> String
    func generate(_ prompt: DigestPrompt) async throws -> DigestGeneration
}

public struct DigestWorker: Sendable {
    private let generator: any DigestTextGenerator

    public init(generator: any DigestTextGenerator) {
        self.generator = generator
    }

    public func serve<Lines: AsyncSequence>(
        _ lines: Lines,
        write: (String) -> Void
    ) async throws where Lines.Element == String {
        for try await line in lines {
            write(await reply(to: line))
        }
    }

    public func reply(to line: String) async -> String {
        let reply: DigestWorkerReply
        do {
            reply = try await answer(DigestWorkerLine.decode(DigestWorkerRequest.self, from: line))
        } catch {
            reply = .failed(String(describing: error))
        }
        return (try? DigestWorkerLine.encode(reply))
            ?? #"{"error":"the worker could not encode its reply"}"#
    }

    private func answer(_ request: DigestWorkerRequest) async throws -> DigestWorkerReply {
        guard let user = request.user else {
            return .isReady(model: try await generator.prepare())
        }
        let prompt = DigestPrompt(
            system: request.system ?? "",
            user: user,
            maxTokens: request.maxTokens ?? 512,
            grammar: request.grammar
        )
        return .generated(try await generator.generate(prompt))
    }
}
