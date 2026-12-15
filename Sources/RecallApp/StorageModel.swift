import Observation

@MainActor
@Observable
final class StorageModel {
    private(set) var overview: StorageOverview?
    private(set) var failed = false
    private let read: @MainActor () async throws -> StorageOverview?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(read: @escaping @MainActor () async throws -> StorageOverview?) {
        self.read = read
    }

    func refresh() {
        reading?.cancel()
        reading = Task {
            do {
                let overview = try await read()
                guard !Task.isCancelled else { return }
                self.overview = overview
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
