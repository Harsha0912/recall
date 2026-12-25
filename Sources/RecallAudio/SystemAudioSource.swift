import Foundation

protocol SystemAudioSource: AnyObject, Sendable {
    var delivery: AudioDelivery? { get }
    func permission() -> AudioPermission
    func listedApps(session: Int) async throws -> [ListedApp]
    func start(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws
    func update(session: Int, filter: SystemAudioFilter) async throws
    func stop(session: Int) async
    func leavesOut(_ app: ListedApp, session: Int) -> Bool
    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws
    func switchToSpare(session: Int) -> Task<Void, Never>?
    func closeSpare() async
}

extension SystemAudioSource {
    func openSpare(
        session: Int,
        filter: SystemAudioFilter,
        authorized: @escaping @Sendable () -> Bool,
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        throw CancellationError()
    }

    func switchToSpare(session: Int) -> Task<Void, Never>? { nil }

    func closeSpare() async {}

    var delivery: AudioDelivery? { nil }

    func leavesOut(_ app: ListedApp, session: Int) -> Bool { false }
}

struct ListedApp: Hashable, Sendable {
    var processID: Int32
    var bundleID: String
}

enum SystemAudioFilter: Equatable, Sendable {
    case leavingOut(Set<Int32>)
    case naming(Set<ListedApp>)
    case only(ListedApp)
    case hearingNothing

    func leavesOutMore(than other: SystemAudioFilter) -> Bool {
        switch (self, other) {
        case (.hearingNothing, .hearingNothing): false
        case (.hearingNothing, .leavingOut), (.hearingNothing, .naming): true
        case (.leavingOut, .hearingNothing), (.naming, .hearingNothing): false
        case (.only(let mine), .only(let theirs)): mine != theirs
        case (.only, _), (_, .only): true
        case (.leavingOut(let mine), .leavingOut(let theirs)): !mine.isSubset(of: theirs)
        case (.naming, .leavingOut): true
        case (.leavingOut, .naming), (.naming, .naming): false
        }
    }

    var namesApps: Bool {
        if case .naming = self { true } else { false }
    }
}
