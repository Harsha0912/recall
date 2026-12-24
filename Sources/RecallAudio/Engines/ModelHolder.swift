import Foundation

actor ModelHolder<Model: Sendable> {
    struct Files: Sendable {
        var areHere: @Sendable () -> Bool
        var download: @Sendable () async throws -> Void
        var load: @Sendable () async throws -> Model
        var repair: @Sendable () async throws -> Void
        var tidy: @Sendable () -> Void = {}
    }

    enum Repairs {
        case afterThreeFailures
        case atOnce

        var failures: Int { self == .atOnce ? 2 : 3 }
    }

    private let name: String
    private let files: Files
    private let repairs: Repairs
    private let retryDelay: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private var model: Model?
    private var loading: Task<Model, any Error>?
    private var lastFailure: (at: ContinuousClock.Instant, error: TranscriptionError)?
    private var failedLoads = 0
    private var hasNewCopy = false

    init(
        name: String,
        files: Files,
        repairs: Repairs,
        retryDelay: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.name = name
        self.files = files
        self.repairs = repairs
        self.retryDelay = retryDelay
        self.now = now
    }

    func loaded() async throws -> Model {
        if let model { return model }
        if let loading { return try await loading.value }
        if let lastFailure, now() - lastFailure.at < retryDelay { throw lastFailure.error }
        let task = Task { try await load() }
        loading = task
        return try await task.value
    }

    private func load() async throws -> Model {
        defer { loading = nil }
        do {
            let loaded = try await openFiles()
            model = loaded
            failedLoads = 0
            hasNewCopy = false
            lastFailure = nil
            files.tidy()
            return loaded
        } catch {
            lastFailure = (now(), error)
            throw error
        }
    }

    private func openFiles() async throws(TranscriptionError) -> Model {
        if !files.areHere() {
            do {
                try await files.download()
            } catch {
                throw Self.downloadFailure(error, model: name)
            }
        }
        var loadError: any Error
        repeat {
            do {
                return try await files.load()
            } catch {
                loadError = error
                guard !hasNewCopy else { throw notLoaded(error) }
                failedLoads += 1
                guard repairs == .atOnce || failedLoads >= repairs.failures else {
                    throw notLoaded(error)
                }
            }
        } while failedLoads < repairs.failures
        do {
            try await files.repair()
        } catch {
            let reason = "\(Self.reason(loadError))\nNo new copy yet: \(Self.reason(error))"
            throw ModelNetworkFailure.matches(error)
                ? .modelUnreachable(model: name, reason: reason)
                : .modelNotLoaded(model: name, reason: reason)
        }
        hasNewCopy = true
        do {
            return try await files.load()
        } catch {
            throw notLoaded(error)
        }
    }

    private func notLoaded(_ error: any Error) -> TranscriptionError {
        .modelNotLoaded(model: name, reason: Self.reason(error))
    }

    static func downloadFailure(_ error: any Error, model: String) -> TranscriptionError {
        ModelNetworkFailure.matches(error)
            ? .modelUnreachable(model: model, reason: reason(error))
            : .modelUnavailable(model: model, reason: reason(error))
    }

    private static func reason(_ error: any Error) -> String {
        error.localizedDescription.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
