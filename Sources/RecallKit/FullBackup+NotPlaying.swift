import Foundation
import RecallDrive
import RecallStorage

extension FullBackup {
    func countNotPlaying() async throws -> Int {
        let neverSent = try database.video.filesWithoutFrames()
        let elsewhere = try database.finishedRecordings(before: .distantFuture)
            .filter { recording in
                wholeSize(of: recording) == nil
                    && (!neverSent.contains(recording.file) || isOnThisMac(recording.file))
            }
            .map(\.file)
        let player = try player()
        let keepsArchive = GoogleDriveSwitch.isOn(in: dataDirectory)
        guard !elsewhere.isEmpty, player != nil || keepsArchive else { return elsewhere.count }
        let drive: DriveClient
        if let player {
            drive = try await player.connect()
        } else {
            drive = await connect()
        }
        let listed = try await drive.list()
        let stored = StoredRecordings(player == nil ? [] : listed, owner: owner)
        let archived = Dictionary(grouping: keepsArchive ? listed : [], by: \.name)
        return elsewhere.count { file in
            let copies = [stored.copy(of: file, preferring: nil)].compactMap { $0 }
            let isStored = copies.contains {
                (try? DriveFile.onlyCopy(of: $0.name, in: [$0])) != nil
            }
            return !isStored
                && (try? DriveFile.onlyCopy(of: file, in: archived[file] ?? [])) == nil
        }
    }
}
