import Foundation

package struct BackupSpace: Equatable, Sendable {
    package static let recordingCopies = "recording-copies"

    package let staging: Int64
    package let safetyCopies: Int64

    package var total: Int64 { staging + safetyCopies }

    package init(in directory: URL) {
        staging = [BackupStaging.folderName, Self.recordingCopies].reduce(0) { total, name in
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            return MediaSweep.files(under: folder).reduce(total) {
                $0 + Self.size(of: folder.appendingPathComponent($1))
            }
        }
        safetyCopies = SafetyCopy.names(in: directory).reduce(0) {
            $0 + Self.size(of: directory.appendingPathComponent($1))
        }
    }

    private static func size(of file: URL) -> Int64 {
        let found = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (found?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
