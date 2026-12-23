import Testing

final class IndexerRests: Sendable {
    static let patience = 10

    private let rests = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func sleep(_ duration: Duration) async {
        record()
        try? await Task.sleep(for: duration)
    }

    func record() {
        rests.continuation.yield()
    }

    func until(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () async throws -> Bool
    ) async rethrows {
        let timeout = Task { [signal = rests.continuation] in
            try await Task.sleep(for: .seconds(180))
            signal.finish()
        }
        defer { timeout.cancel() }

        var events = rests.stream.makeAsyncIterator()
        if try await condition() { return }
        for _ in 0..<Self.patience {
            guard await events.next() != nil else {
                Issue.record(
                    "Indexer stopped reporting progress or the wait exceeded 180 seconds",
                    sourceLocation: sourceLocation
                )
                return
            }
            if try await condition() { return }
        }
        Issue.record(
            "Indexer did not reach the expected state after ten rests",
            sourceLocation: sourceLocation
        )
    }
}
