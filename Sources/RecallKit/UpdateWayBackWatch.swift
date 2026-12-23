import Foundation

struct UpdateWayBackWatch {
    enum Health: Equatable {
        case silent
        case starting
        case working
        case noLibrary
    }

    struct Sight: Equatable {
        var ownerAlive = false
        var installing = false
        var installed: String?
        var missing = false
        var running: Int32?
        var health = Health.silent
    }

    enum Step: Equatable {
        case wait
        case open
        case goBack(stopping: Int32?)
        case finished
        case leave
    }

    static let steadyFor: TimeInterval = 30
    static let absentFor: TimeInterval = 20
    static let installFor: TimeInterval = 600
    static let silentFor: TimeInterval = 300
    static let noLibraryFor: TimeInterval = 180
    static let startingFor: TimeInterval = 1_800
    static let ownerFor: TimeInterval = 3_600

    let version: String
    let hadLibrary: Bool
    private let began: TimeInterval
    private var current: Sight?
    private var since: TimeInterval
    private var opens = 0
    private var sawLibrary = false
    private(set) var updatedTo: String?

    init(version: String, hadLibrary: Bool, at uptime: TimeInterval) {
        self.version = version
        self.hadLibrary = hadLibrary
        began = uptime
        since = uptime
    }

    mutating func again(at uptime: TimeInterval) { since = uptime }

    mutating func next(_ sight: Sight, at uptime: TimeInterval) -> Step {
        if sight != current {
            current = sight
            since = uptime
        }
        let held = uptime - since
        if let installed = sight.installed, installed != version { updatedTo = installed }
        if sight.ownerAlive { return uptime - began >= Self.ownerFor ? .leave : .wait }
        let updated = sight.installed != version
        guard let pid = sight.running else {
            guard held >= (sight.installing ? Self.installFor : Self.absentFor) else {
                return .wait
            }
            if sight.missing, updatedTo != nil { return .leave }
            if opens == 0 || (!updated && opens == 1) {
                opens += 1
                since = uptime
                return .open
            }
            return updated ? .goBack(stopping: nil) : .leave
        }
        switch sight.health {
        case .working:
            sawLibrary = true
            return held >= Self.steadyFor ? .finished : .wait
        case .silent:
            guard held >= Self.silentFor else { return .wait }
            return updated ? .goBack(stopping: pid) : .leave
        case .noLibrary:
            guard held >= Self.noLibraryFor else { return .wait }
            return updated && hadLibrary && !sawLibrary ? .goBack(stopping: pid) : .leave
        case .starting:
            return held >= Self.startingFor ? .leave : .wait
        }
    }
}
