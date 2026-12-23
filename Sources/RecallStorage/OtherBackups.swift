import Foundation

public struct OtherBackups: Equatable, Sendable {
    package var finished: Set<UUID>
    package var unfinished: Set<UUID>

    package init(finished: Set<UUID> = [], unfinished: Set<UUID> = []) {
        self.finished = finished
        self.unfinished = unfinished
    }

    package func covers(_ found: OtherBackups) -> Bool {
        found.finished.isSubset(of: finished)
            && found.unfinished.isSubset(of: finished.union(unfinished))
    }
}

extension BackupNames {
    func otherBackups(in files: [String], besides source: UUID) -> OtherBackups {
        let finished = Set(files.compactMap(backupID(ofManifest:))).subtracting([source])
        let all = Set(files.compactMap(backupID(ofFile:))).subtracting([source])
        return OtherBackups(finished: finished, unfinished: all.subtracting(finished))
    }
}
