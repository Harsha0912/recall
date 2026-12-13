import Foundation

protocol SystemAudioSource: AnyObject, Sendable {
    func permission() -> AudioPermission
    func listedApps(session: Int) async throws -> [ListedApp]
    func start(
        session: Int,
        filter: SystemAudioFilter,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws
    func update(session: Int, filter: SystemAudioFilter) async throws
    func stop(session: Int) async
}

struct ListedApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
}

enum SystemAudioFilter: Equatable, Sendable {
    case leavingOut(Set<Int32>)
    case hearingNothing

    func leavesOutMore(than other: SystemAudioFilter) -> Bool {
        switch (self, other) {
        case (.hearingNothing, .hearingNothing): false
        case (.hearingNothing, .leavingOut): true
        case (.leavingOut, .hearingNothing): false
        case (.leavingOut(let mine), .leavingOut(let theirs)): !mine.isSubset(of: theirs)
        }
    }
}
