import Foundation
import RecallCore
import os

final class AudioSaveGate: Sendable {
    private struct Discards {
        var requests = 0
        var handledDelete: Date?
    }

    private static let requestPrecision: TimeInterval = 1
    private let discards = OSAllocatedUnfairLock(initialState: Discards())
    private let savedControl: @Sendable () -> RecordingState

    init(savedControl: @escaping @Sendable () -> RecordingState) {
        self.savedControl = savedControl
    }

    var discardRequests: Int { discards.withLock { $0.requests } }

    func discardSaves() { discards.withLock { $0.requests += 1 } }

    func handleSavedDelete() {
        guard let request = savedControl().discardBuffersRequestedAt else { return }
        discards.withLock { $0.handledDelete = request }
    }

    func permission(
        startedAt: Date,
        answered: Int,
        input: AudioSavePermission
    ) -> AudioSavePermission {
        AudioSavePermission(automatic: input.automatic) { [self] in
            let control = savedControl()
            guard !control.paused else { return false }
            let current = discards.withLock { $0 }
            guard current.requests == answered else { return false }
            if let request = control.discardBuffersRequestedAt,
                request != current.handledDelete,
                request.addingTimeInterval(Self.requestPrecision) > startedAt
            {
                return false
            }
            return input.allows()
        }
    }
}
