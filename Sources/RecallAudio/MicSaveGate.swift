import Foundation
import RecallCore
import os

final class MicSaveGate: Sendable {
    private let requested = OSAllocatedUnfairLock(initialState: 0)
    private let savedControl: @Sendable () -> RecordingState

    init(savedControl: @escaping @Sendable () -> RecordingState) {
        self.savedControl = savedControl
    }

    var discardRequests: Int { requested.withLock { $0 } }

    func discardSaves() { requested.withLock { $0 += 1 } }

    func permission(answered: Int, input: AudioSavePermission) -> AudioSavePermission {
        AudioSavePermission(automatic: input.automatic) { [self] in
            discardRequests == answered && !savedControl().paused && input.allows()
        }
    }
}
