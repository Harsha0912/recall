import CoreGraphics
import CryptoKit
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private func darkness(of image: CGImage, x: Int, y: Int) throws -> Int {
    var pixel = [UInt8](repeating: 0, count: 1)
    let context = try #require(
        CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
    )
    context.draw(
        image,
        in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height)
    )
    return 255 - Int(pixel[0])
}

private func savedMovie(_ test: VisualTestFolder) async throws -> (VideoSegment, [FrameRecord]) {
    let recorder = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow()
    )
    for step in 0..<3 {
        await recorder.handle(squareFrame(x: step * 100, at: Double(step) * 2))
    }
    await recorder.saveOpenSegments(endingAt: moment(6))
    let frames = try test.context.database.video.frames(from: moment(0), to: moment(6))
    let first = try #require(frames.first)
    let segment = try #require(try test.context.database.video.segment(id: first.videoSegmentID))
    return (segment, frames)
}

private func sealedDigest(_ test: VisualTestFolder, _ file: String) throws -> Data {
    let url = try test.files().folder.url(for: file)
    return Data(SHA256.hash(data: try Data(contentsOf: url)))
}

@Test func aSealedMovieFrameDecodesInMemoryWithNoPlaintextFile() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let (segment, frames) = try await savedMovie(test)
    #expect(frames.count == 3)
    let before = test.allFiles()

    let movie = try test.files().read(segment.file, sealedSHA256: sealedDigest(test, segment.file))
    for (step, frame) in frames.enumerated() {
        let image = try await MemoryMovieFrame.image(
            movie: movie,
            offsetMilliseconds: frame.offsetMilliseconds,
            elapsed: frame.capturedAt.timeIntervalSince(segment.startedAt)
        )
        #expect(image.width == 320 && image.height == 192)
        let inside = step * 100 + 48
        let outside = (step * 100 + 160) % 320
        #expect(try darkness(of: image, x: inside, y: 100) > 190)
        #expect(try darkness(of: image, x: outside, y: 100) < 60)
    }

    #expect(test.allFiles() == before)
    #expect(!test.allFiles().contains { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") })
}

@Test func aSealedReadRefusesAMovieThatIsNotTheOneNamed() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let (segment, _) = try await savedMovie(test)
    var digest = try sealedDigest(test, segment.file)
    digest[0] ^= 1

    #expect(throws: SealedReadError.digestMismatch) {
        try test.files().read(segment.file, sealedSHA256: digest)
    }
    #expect(throws: SealedReadError.digestMismatch) {
        try test.files().read(segment.file, sealedSHA256: Data())
    }
}

@Test func aSealedReadFromAnotherKeyIsRefusedAsDamaged() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let (segment, _) = try await savedMovie(test)
    let digest = try sealedDigest(test, segment.file)
    let stranger = try EncryptedFileStore(dataDirectory: test.folder, key: DatabaseKey.random())

    #expect(throws: EncryptedFileError.damaged) {
        try stranger.read(segment.file, sealedSHA256: digest)
    }
}

@Test func aMemoryMovieNeverGuessesBetweenSamples() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let (segment, frames) = try await savedMovie(test)
    let movie = try test.files().read(segment.file, sealedSHA256: sealedDigest(test, segment.file))
    let frame = try #require(frames.dropFirst().first)
    let between = frame.offsetMilliseconds + 700

    await #expect(throws: FrameReaderError.unverifiedFrame) {
        try await MemoryMovieFrame.image(
            movie: movie,
            offsetMilliseconds: between,
            elapsed: Double(between) / 1000
        )
    }
    await #expect(throws: FrameReaderError.unverifiedFrame) {
        try await MemoryMovieFrame.image(
            movie: movie,
            offsetMilliseconds: frame.offsetMilliseconds,
            elapsed: frame.capturedAt.timeIntervalSince(segment.startedAt) + 5
        )
    }
}
