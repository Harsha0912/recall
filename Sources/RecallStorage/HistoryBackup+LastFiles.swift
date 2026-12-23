import Foundation

extension HistoryBackup {
    package func filesOfLastBackup(in stored: [BackupFile]) throws -> [BackupFile]? {
        guard let line = try database.recordedLine(),
            let last = try database.finishedBackups().last
        else { return nil }
        let names = BackupNames(owner: keys.fingerprint, line: line.id)
        let history = stored.filter { $0.name.hasPrefix(names.backup(last)) }
        let keyFiles = stored.filter { names.holds($0.name, as: .keys) }
        guard !keyFiles.isEmpty, history.contains(where: { $0.name == names.manifest(last) })
        else { return nil }
        return history + keyFiles
    }
}
