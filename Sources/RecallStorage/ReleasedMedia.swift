import Darwin
import Foundation

package enum ReleasedMedia {
    static let suffix = ".released"

    package static func release(_ file: String, in folder: MediaFolder) throws -> Bool {
        let url = try folder.url(for: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let note = try folder.url(for: notePath(for: file)).path
        let noted = FileManager.default.createFile(atPath: note, contents: Data())
        do {
            guard try PendingMediaRows.unlinkPending(url) else { return false }
        } catch {
            if noted { Darwin.unlink(note) }
            throw error
        }
        if !noted { FileManager.default.createFile(atPath: note, contents: Data()) }
        return true
    }

    package static func forget(_ file: String, in folder: MediaFolder) throws -> Bool {
        try PendingMediaRows.unlinkPending(folder.url(for: notePath(for: file)))
    }

    static func notePath(for file: String) -> String {
        let folder = (file as NSString).deletingLastPathComponent
        return "\(folder)/.\((file as NSString).lastPathComponent)\(suffix)"
    }

    static func isNote(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(".") && name.hasSuffix(suffix)
    }

    static func file(forNote path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent.dropFirst().dropLast(suffix.count)
        return "\(folder)/\(name)"
    }

    static func finish(
        in database: RecallDatabase,
        folder: MediaFolder,
        into report: inout MediaSweepReport
    ) {
        for path in MediaSweep.files(under: folder.root).filter(isNote).sorted() {
            let file = file(forNote: "\(MediaFolder.folderName)/\(path)")
            do {
                guard try !FileManager.default.fileExists(atPath: folder.url(for: file).path) else {
                    _ = try forget(file, in: folder)
                    continue
                }
                try database.inTransaction {
                    for table in ["audio_segments", "video_segments"] {
                        let rows = try database.database.prepare(
                            "DELETE FROM \(table) WHERE file = ?"
                        )
                        try rows.bind(file, at: 1)
                        _ = try rows.step()
                    }
                }
                _ = try forget(file, in: folder)
            } catch {
                report.errors.append("recording deleted early: \(error)")
                if (error as? StorageError)?.isDiskFull == true { report.ranOutOfSpace = true }
            }
        }
    }
}
