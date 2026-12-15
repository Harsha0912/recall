import Observation

@MainActor
@Observable
final class ClaudeModel {
    private(set) var note: String?
    private(set) var failed = false
    private let read: @MainActor () async throws -> String?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(read: @escaping @MainActor () async throws -> String?) {
        self.read = read
    }

    func clear() {
        reading?.cancel()
        note = nil
    }

    func refresh() {
        reading?.cancel()
        reading = Task {
            do {
                let note = try await read()
                guard !Task.isCancelled else { return }
                self.note = note
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}
