import Foundation
import RecallStorage

public protocol StoredAudioReader: Sendable {
    func samples(of segment: AudioSegment) throws -> [Float]
}

public struct EncryptedAudioReader: StoredAudioReader {
    private let mediaFiles: LazyMediaFiles

    public init(mediaFiles: LazyMediaFiles) {
        self.mediaFiles = mediaFiles
    }

    public func samples(of segment: AudioSegment) throws -> [Float] {
        let plainFile = try mediaFiles.store().decryptToTemporaryFile(segment.file)
        defer { try? FileManager.default.removeItem(at: plainFile) }
        return try AudioFileReader.samples(from: plainFile)
    }
}
