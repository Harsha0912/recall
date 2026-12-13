import Foundation

final class AudioSampleBatcher: @unchecked Sendable {
    static let batchSamples = AudioChunk.transcriptionSampleRate / 10
    static let gapTolerance: Duration = .milliseconds(100)

    private let lock = NSLock()
    private let minimumSamples: Int
    private let deliver: @Sendable (AudioSamples) -> Void
    private var pending: AudioSamples?
    private var closed = false

    init(
        minimumSamples: Int = AudioSampleBatcher.batchSamples,
        deliver: @escaping @Sendable (AudioSamples) -> Void
    ) {
        self.minimumSamples = minimumSamples
        self.deliver = deliver
    }

    func add(_ piece: AudioSamples) {
        guard !piece.samples.isEmpty else { return }
        lock.withLock {
            guard !closed else {
                deliver(piece)
                return
            }
            if let batch = pending, !Self.follows(batch, with: piece) {
                pending = nil
                deliver(batch)
            }
            if pending == nil {
                pending = piece
            } else {
                pending?.samples.append(contentsOf: piece.samples)
            }
            if let batch = pending, batch.samples.count >= minimumSamples {
                pending = nil
                deliver(batch)
            }
        }
    }

    func close() {
        lock.withLock {
            closed = true
            if let batch = pending {
                pending = nil
                deliver(batch)
            }
        }
    }

    func discard() {
        lock.withLock { pending = nil }
    }

    static func follows(_ batch: AudioSamples, with piece: AudioSamples) -> Bool {
        let seconds = Double(batch.samples.count) / Double(AudioChunk.transcriptionSampleRate)
        let drift = piece.heardAt - (batch.heardAt + .seconds(seconds))
        return drift <= gapTolerance && drift >= .zero - gapTolerance
    }
}
