import Foundation
import ScreenCaptureKit

protocol AudioStreamDriver: AnyObject, Sendable {
    associatedtype Stream: AnyObject

    func add(_ type: SCStreamOutputType, to stream: Stream) throws
    func remove(_ type: SCStreamOutputType, from stream: Stream) throws
    func startCapture(_ stream: Stream) async throws
    func stopCapture(_ stream: Stream) async throws
}

final class AudioStreamLifecycle<Driver: AudioStreamDriver, Content>: @unchecked Sendable {
    typealias Stream = Driver.Stream

    struct State {
        var listings = AudioSourceListings<Content>()
        var callbacks = AudioStreamCallbacks<Stream>()
        var leftOut: [Int32: String] = [:]
        var tally: AudioDelivery?
        var starting = false

        mutating func detach(_ stream: Stream) -> (@Sendable (String) -> Void)? {
            guard callbacks.stream === stream else { return nil }
            leftOut = [:]
            starting = false
            return callbacks.stopped(stream)
        }
    }

    private final class PendingStart: @unchecked Sendable {
        let stream: Stream
        var removal: Task<Void, Never>?

        init(_ stream: Stream) {
            self.stream = stream
        }
    }

    private let lock = NSLock()
    private var state = State()

    func withLock<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&state) }
    }

    func start(
        _ stream: Stream,
        driver: Driver,
        session: Int,
        excluded: [Int32: String],
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        try driver.add(.audio, to: stream)
        do {
            try driver.add(.screen, to: stream)
        } catch {
            try? driver.remove(.audio, from: stream)
            throw error
        }

        do {
            try withLock { state in
                try state.listings.check(session: session)
                guard state.callbacks.stream == nil else { throw CancellationError() }
                state.callbacks = AudioStreamCallbacks(
                    stream: stream,
                    onSamples: onSamples,
                    onStop: onStop
                )
                state.starting = true
                state.tally?.begin(session: session, at: .now)
            }
        } catch {
            removeOutputs(stream, driver: driver)
            throw error
        }

        let pending = PendingStart(stream)
        var started = false
        do {
            try await withTaskCancellationHandler {
                try withLock { state in
                    try state.listings.check(session: session)
                    guard state.callbacks.stream === stream else { throw CancellationError() }
                }
                try await driver.startCapture(stream)
            } onCancel: {
                self.withLock { state in
                    guard state.starting, state.detach(pending.stream) != nil else { return }
                    pending.removal = Task {
                        self.removeOutputs(pending.stream, driver: driver)
                    }
                }
            }
            started = true
            try withLock { state in
                try state.listings.check(session: session)
                guard state.callbacks.stream === stream else { throw CancellationError() }
                state.starting = false
                state.leftOut = excluded
            }
        } catch {
            let (detached, removal) = withLock { state in
                (state.detach(stream) != nil, pending.removal)
            }
            if detached { removeOutputs(stream, driver: driver) }
            await removal?.value
            if started { try? await driver.stopCapture(stream) }
            throw error
        }
    }

    func stop(session: Int, driver: Driver) async {
        let detached = withLock { state -> (Stream, Bool)? in
            guard state.listings.reset(to: session), let stream = state.callbacks.stream else {
                return nil
            }
            let starting = state.starting
            _ = state.detach(stream)
            return (stream, starting)
        }
        guard let (stream, starting) = detached else { return }
        removeOutputs(stream, driver: driver)
        if !starting { try? await driver.stopCapture(stream) }
    }

    func didStop(_ stream: Stream, driver: Driver, reason: String) {
        guard let onStop = withLock({ $0.detach(stream) }) else { return }
        removeOutputs(stream, driver: driver)
        onStop(reason)
    }

    private func removeOutputs(_ stream: Stream, driver: Driver) {
        try? driver.remove(.audio, from: stream)
        try? driver.remove(.screen, from: stream)
    }
}
