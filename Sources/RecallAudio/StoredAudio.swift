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
        var data = Data()
        try mediaFiles.store().forEachChunk(of: segment.file) { chunk in
            guard chunk.count <= AACFile.maximumBytes - data.count else {
                throw CocoaError(.fileReadTooLarge)
            }
            data.append(chunk)
        }
        return try AACFile.decode(data)
    }
}
