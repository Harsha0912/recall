import Foundation

public protocol DigestTextModel: AnyObject {
    func generate(_ prompt: DigestPrompt) throws -> DigestGeneration
}

public struct DigestWorkerLoop {
    private let load: () throws -> any DigestTextModel

    public init(load: @escaping () throws -> any DigestTextModel) {
        self.load = load
    }

    public func serve<Lines: Sequence>(_ lines: Lines, write: (String) -> Void)
    where Lines.Element == String {
        var model: (any DigestTextModel)?
        var loadSeconds = 0.0
        for line in lines where !line.isEmpty {
            let reply: DigestWorkerReply
            do {
                let prompt = try DigestWorkerLine.decode(DigestPrompt.self, from: line)
                let current: any DigestTextModel
                if let model {
                    current = model
                } else {
                    let started = Date()
                    current = try load()
                    model = current
                    loadSeconds = Date().timeIntervalSince(started)
                }
                var generation = try current.generate(prompt)
                generation.loadSeconds = loadSeconds
                loadSeconds = 0
                reply = DigestWorkerReply(generation: generation)
            } catch {
                reply = DigestWorkerReply(error: String(describing: error))
            }
            write(
                (try? DigestWorkerLine.encode(reply))
                    ?? #"{"error":"the worker could not encode its reply"}"#
            )
        }
    }
}
