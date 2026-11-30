import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

/// The brightness (0 to 255) of one pixel of `image`, with (0, 0) at the
/// top-left corner.
private func brightness(of image: CGImage, x: Int, y: Int) throws -> Int {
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
    // Draw the image shifted so the wanted pixel lands on our one pixel.
    context.draw(
        image,
        in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height)
    )
    return Int(pixel[0])
}

@Test func aSavedFrameComesBackAsTheSamePicture() async throws {
    let test = try VisualTestFolder()
    defer { try? FileManager.default.removeItem(at: test.folder) }
    let frames = FrameRecorder(
        context: test.context,
        source: FakeFrameSource(),
        frontWindow: FakeFrontWindow()
    )
    // The square sits at x 0, 100 and 200 in three frames, two seconds apart.
    for step in 0..<3 {
        await frames.handle(squareFrame(x: step * 100, at: Double(step) * 2))
    }
    await frames.saveOpenSegments(endingAt: moment(6))

    let reader = FrameReader(database: test.context.database, files: try test.files())
    let frame = try #require(try reader.frame(nearest: moment(2.4)))
    #expect(frame.capturedAt == moment(2))

    let image = try await reader.image(of: frame)
    #expect(image.width == 320 && image.height == 192)
    // In the middle frame the square covers x 100 to 196; y 56 to 152 from the top.
    #expect(try brightness(of: image, x: 150, y: 100) < 60)
    #expect(try brightness(of: image, x: 30, y: 100) > 190)
    #expect(try brightness(of: image, x: 250, y: 100) > 190)

    // The decrypted copy is gone once the image is back.
    let playback = try test.files().playbackFolder
    #expect(playback.path.hasPrefix(test.folder.path))
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: playback.path)) ?? []
    #expect(!leftovers.contains { $0.hasSuffix(".mp4") })
}

@Test func aFrameIsWrittenAsAPrivatePNG() throws {
    let test = try VisualTestFolder()
    let context = try #require(
        CGContext(
            data: nil,
            width: 64,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
    )
    let image = try #require(context.makeImage())
    let output = test.folder.appendingPathComponent("frame.png")

    try FrameReader.writePNG(image, to: output)

    let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let header = try Data(contentsOf: output).prefix(4)
    #expect(header == Data([0x89, 0x50, 0x4E, 0x47]))
}
