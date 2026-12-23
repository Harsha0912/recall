import RecallStorage
import os

final class ClipClaims: Sendable {
    private struct State {
        var inUse: Set<AudioSegment.Identity> = []
        var taken: [AudioSegment.Identity] = []
        var withWords: [AudioSegment.Identity] = []
        var takenFiles: [String] = []
    }

    private static let mostKept = 512
    private let state = OSAllocatedUnfairLock(initialState: State())

    func take(_ clips: [AudioSegment]) -> [AudioSegment] {
        state.withLock { state in
            let free = clips.filter { clip in
                guard let identity = clip.identity else { return false }
                return !state.inUse.contains(identity) && !state.taken.contains(identity)
                    && !state.withWords.contains(identity)
            }
            Self.remember(free.compactMap(\.identity), in: &state.taken)
            return free
        }
    }

    func take(files: [String]) -> [String] {
        state.withLock { state in
            let kept = Set((Array(state.inUse) + state.withWords).map(\.file))
            let free = files.filter { !kept.contains($0) }
            Self.remember(free, in: &state.takenFiles)
            return free
        }
    }

    func isTaken(_ identity: AudioSegment.Identity) -> Bool {
        state.withLock { Self.isTaken(identity, in: $0) }
    }

    func takeAllButKept(_ clips: [AudioSegment]) -> [AudioSegment] {
        state.withLock { state in
            let free = clips.filter { clip in
                guard let identity = clip.identity else { return true }
                return !state.inUse.contains(identity) && !state.withWords.contains(identity)
            }
            let new = free.compactMap(\.identity).filter { !state.taken.contains($0) }
            Self.remember(new, in: &state.taken)
            return free
        }
    }

    func use(_ identity: AudioSegment.Identity) -> Bool {
        state.withLock { state in
            guard !Self.isTaken(identity, in: state) else { return false }
            state.inUse.insert(identity)
            return true
        }
    }

    func release(_ identity: AudioSegment.Identity) {
        state.withLock { _ = $0.inUse.remove(identity) }
    }

    func gotWords(_ identity: AudioSegment.Identity) {
        state.withLock { state in
            state.inUse.remove(identity)
            Self.remember([identity], in: &state.withWords)
        }
    }

    private static func isTaken(_ identity: AudioSegment.Identity, in state: State) -> Bool {
        state.taken.contains(identity) || state.takenFiles.contains(identity.file)
    }

    private static func remember<Item>(_ new: [Item], in known: inout [Item]) {
        known += new
        known.removeFirst(max(0, known.count - mostKept))
    }
}
