import Foundation
import RecallStorage

/// Reads the samples of an audio segment that was saved earlier, so
/// transcription can catch up on audio it did not get to live.
///
/// Tests use a fake that returns fixed samples, so they need no audio files.
public protocol StoredAudioReader: Sendable {
    /// The segment's audio as 16 kHz mono samples.
    func samples(of segment: AudioSegment) throws -> [Float]
}

/// Decrypts a saved audio file into a private temporary file, reads it with
/// AVFoundation, and deletes the temporary file again.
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
