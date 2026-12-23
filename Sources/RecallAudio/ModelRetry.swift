import Foundation
import os

final class ModelRetry: Sendable {
    private struct State {
        var recording = false
        var held = false
        var triesAgain = false
        var wait: Duration
        var round = 0
        var timer: Task<Void, Never>?
        var catchUp: @Sendable () -> Void = {}

        mutating func cancel() {
            timer?.cancel()
            timer = nil
            round += 1
        }
    }

    private let first: Duration
    private let state: OSAllocatedUnfairLock<State>

    init(first: Duration) {
        self.first = first
        state = OSAllocatedUnfairLock(initialState: State(wait: first))
    }

    deinit {
        state.withLock { $0.cancel() }
    }

    var isWaitingForTheModel: Bool { state.withLock { $0.held } }

    func onReady(_ catchUp: @escaping @Sendable () -> Void) {
        state.withLock { $0.catchUp = catchUp }
    }

    func setRecording(_ recording: Bool) {
        state.withLock { state in
            guard state.recording != recording else { return }
            state.recording = recording
            state.cancel()
            state.wait = first
            if state.triesAgain { schedule(&state) }
        }
    }

    func modelUnreachable() {
        state.withLock { state in
            state.held = true
            state.triesAgain = true
            schedule(&state)
        }
    }

    func tryAgainLater() {
        state.withLock { state in
            state.triesAgain = true
            schedule(&state)
        }
    }

    func modelUnavailable() {
        state.withLock { state in
            state.held = true
            state.triesAgain = false
            state.cancel()
        }
    }

    func modelLoaded() {
        let catchUp = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.held else { return nil }
            state.held = false
            state.triesAgain = !state.recording
            state.wait = first
            state.cancel()
            return state.recording ? state.catchUp : nil
        }
        catchUp?()
    }

    private func schedule(_ state: inout State) {
        guard state.recording, state.timer == nil else { return }
        let wait = state.wait
        let round = state.round
        state.wait = min(wait * 2, first * 10)
        state.timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.fire(round)
        }
    }

    private func fire(_ round: Int) {
        let catchUp = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.recording, state.round == round else { return nil }
            state.triesAgain = false
            state.cancel()
            return state.catchUp
        }
        catchUp?()
    }
}
