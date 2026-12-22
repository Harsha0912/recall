import Foundation
import ScreenCaptureKit

protocol AudioStreamDriver: AnyObject, Sendable {
    associatedtype Stream: AnyObject

    func add(_ type: SCStreamOutputType, to stream: Stream) throws
    func remove(_ type: SCStreamOutputType, from stream: Stream) throws
    func startCapture(_ stream: Stream, authorized: @Sendable () -> Bool) async throws
    func stopCapture(_ stream: Stream) async throws
}

final class AudioStreamLifecycle<Driver: AudioStreamDriver, Content>: @unchecked Sendable {
    typealias Stream = Driver.Stream

    struct State {
        var listings = AudioSourceListings<Content>()
        var callbacks = AudioStreamCallbacks<Stream>()
        var leftOut: [Int32: String] = [:]
        var tally: AudioDelivery?
        fileprivate var pending: PendingStart?

        mutating func detach(_ stream: Stream) -> (@Sendable (String) -> Void)? {
            guard callbacks.stream === stream else { return nil }
            leftOut = [:]
            pending = nil
            return callbacks.stopped(stream)
        }
    }

    fileprivate final class PendingStart: @unchecked Sendable {
        let stream: Stream
        var issued = false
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
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let pending = PendingStart(stream)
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
                state.pending = pending
                state.tally?.begin(session: session, at: .now)
            }
        } catch {
            removeOutputs(stream, driver: driver)
            throw error
        }

        var started = false
        do {
            try await withTaskCancellationHandler {
                try await driver.startCapture(stream) {
                    guard !Task.isCancelled, authorized() else { return false }
                    return self.withLock { state in
                        guard state.pending === pending,
                            (try? state.listings.check(session: session)) != nil
                        else { return false }
                        pending.issued = true
                        return true
                    }
                }
            } onCancel: {
                self.withLock { state in
                    guard state.pending === pending else { return }
                    _ = self.retire(&state, driver: driver)
                }
            }
            started = true
            try withLock { state in
                try state.listings.check(session: session)
                guard state.callbacks.stream === stream else { throw CancellationError() }
                state.pending = nil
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
        let cleanup = withLock { state -> Task<Void, Never>? in
            guard state.listings.reset(to: session) else { return nil }
            return retire(&state, driver: driver)
        }
        await cleanup?.value
    }

    func close(driver: Driver) async {
        await withLock { retire(&$0, driver: driver) }?.value
    }

    func switchTo(
        _ spare: AudioStreamLifecycle,
        session: Int,
        driver: Driver
    ) -> Task<Void, Never>? {
        withLock { state in
            guard (try? state.listings.check(session: session)) != nil,
                state.callbacks.stream != nil, state.pending == nil,
                let (callbacks, leftOut) = spare.handOver()
            else { return nil }
            let closing = retire(&state, driver: driver)
            state.callbacks = callbacks
            state.leftOut = leftOut
            return closing
        }
    }

    private func handOver() -> (AudioStreamCallbacks<Stream>, [Int32: String])? {
        withLock { state in
            guard state.callbacks.stream != nil, state.pending == nil else { return nil }
            defer {
                state.callbacks = AudioStreamCallbacks()
                state.leftOut = [:]
            }
            return (state.callbacks, state.leftOut)
        }
    }

    private func retire(_ state: inout State, driver: Driver) -> Task<Void, Never>? {
        guard let stream = state.callbacks.stream else { return nil }
        let target = state.pending ?? PendingStart(stream)
        let stop = state.pending?.issued ?? true
        _ = state.detach(stream)
        let cleanup = Task {
            self.removeOutputs(target.stream, driver: driver)
            if stop { try? await driver.stopCapture(target.stream) }
        }
        target.removal = cleanup
        return cleanup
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
