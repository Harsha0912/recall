import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallScreen
@testable import RecallServer

private enum SegmentMarker {
    static let colors = [
        0xe82751, 0x12bde2, 0xffbf17, 0x5832d7, 0x16bc66, 0xf344b7, 0x175de8, 0xff7620,
    ]
    static let width = 320
    static let height = 192

    static func frame(_ index: Int, at date: Date) throws -> ScreenFrame {
        let buffer = try #require(PixelBuffers.make(width: width, height: height))
        try fill(buffer, index: index)
        return ScreenFrame(
            pixelBuffer: try #require(PixelBuffers.copy(buffer)),
            capturedAt: date,
            displayID: 7
        )
    }

    private static func fill(_ buffer: CVPixelBuffer, index: Int) throws {
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let y = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for band in colors.indices {
            let rgb = colors[(index + band) % colors.count]
            let (level, cb, cr) = videoRange(rgb)
            for row in 0..<height {
                let mono = (64..<128).contains(row)
                let gray: UInt8 = band == index ? 16 : 235
                let x = band * 40
                memset(y + row * yStride + x, Int32(mono ? gray : level), 40)
                if row.isMultiple(of: 2) {
                    let pair = (uv + row / 2 * uvStride + x).assumingMemoryBound(to: UInt8.self)
                    for i in stride(from: 0, to: 40, by: 2) {
                        pair[i] = mono ? 128 : cb
                        pair[i + 1] = mono ? 128 : cr
                    }
                }
            }
        }
    }

    private static func videoRange(_ rgb: Int) -> (UInt8, UInt8, UInt8) {
        let r = Double(rgb >> 16) / 255
        let g = Double((rgb >> 8) & 255) / 255
        let b = Double(rgb & 255) / 255
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let level = UInt8((16 + 219 * luma).rounded())
        let cb = UInt8((128 + 112 * (b - luma) / 0.9278).rounded())
        let cr = UInt8((128 + 112 * (r - luma) / 0.7874).rounded())
        return (level, cb, cr)
    }

    static func inspectSamples(_ asset: AVURLAsset, expectedMS: [Int]) async throws {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: PixelFormat.screen]
        )
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            try #require(index < expectedMS.count)
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let expected = CMTime(value: Int64(expectedMS[index]), timescale: 1000)
            let buffer = try #require(CMSampleBufferGetImageBuffer(sample))
            let peaks = try planeErrors(buffer, index: index)
            print(
                "marker=\(index) samplePTS=\(pts.value)/\(pts.timescale)"
                    + " roundedMS=\(expectedMS[index]) peakYCbCr=\(peaks)"
            )
            #expect(CMTimeCompare(pts, expected) == 0)
            #expect(peaks.allSatisfy { $0 <= 8 })
            index += 1
        }
        if let error = reader.error {
            let failure = error as NSError
            print("marker reader failed after \(index) frames, code \(failure.code)")
            if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
                print("marker underlying code \(cause.code)")
            }
        }
        #expect(reader.status == .completed)
        #expect(index == expectedMS.count)
    }

    private static func planeErrors(_ buffer: CVPixelBuffer, index: Int) throws -> [Int] {
        try #require(CVPixelBufferGetWidth(buffer) == width)
        try #require(CVPixelBufferGetHeight(buffer) == height)
        try #require(CVPixelBufferGetPixelFormatType(buffer) == PixelFormat.screen)
        try #require(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let y = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
        let yRow = y.advanced(by: 32 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
        let uvRow = uv.advanced(by: 16 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        var peaks = [0, 0, 0]
        for band in colors.indices {
            let x = band * 40 + 20
            let (level, cb, cr) = videoRange(colors[(index + band) % colors.count])
            let luma = yRow.load(fromByteOffset: x, as: UInt8.self)
            let blue = uvRow.load(fromByteOffset: x, as: UInt8.self)
            let red = uvRow.load(fromByteOffset: x + 1, as: UInt8.self)
            peaks[0] = max(peaks[0], abs(Int(luma) - Int(level)))
            peaks[1] = max(peaks[1], abs(Int(blue) - Int(cb)))
            peaks[2] = max(peaks[2], abs(Int(red) - Int(cr)))
        }
        return peaks
    }

    private static func identifies(_ pixel: UnsafePointer<UInt8>, as target: Int) -> Bool {
        let red = Int(pixel[0])
        let green = Int(pixel[1])
        let blue = Int(pixel[2])
        guard max(red, green, blue) - min(red, green, blue) >= 80 else { return false }
        func distance(_ rgb: Int) -> Int {
            let r = red - (rgb >> 16)
            let g = green - ((rgb >> 8) & 255)
            let b = blue - (rgb & 255)
            return r * r + g * g + b * b
        }
        let error = distance(target)
        return error <= 60 * 60 && colors.allSatisfy { $0 == target || distance($0) > error }
    }

    static func matches(_ image: CGImage, index: Int) throws
        -> (color: Bool, mono: Bool)
    {
        try #require(image.width == width && image.height == height)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let layout = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: layout
            )
        )
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) {
            var color = true
            var mono = true
            for band in colors.indices {
                let rgb = colors[(band + index) % colors.count]
                for x in [12, 20, 28] {
                    let column = (band * 40 + x) * 4
                    for row in [12, 32, 52] {
                        let pixel = bytes.advanced(by: row * width * 4 + column)
                        if !identifies(pixel, as: rgb) { color = false }
                    }
                    for channel in 0..<3 {
                        let gray = Int(bytes[96 * width * 4 + column + channel])
                        if abs(gray - (band == index ? 0 : 255)) > 45 { mono = false }
                    }
                }
            }
            return (color, mono)
        }
    }
}

@Test func exactFrameMarkersSurviveFractionalMillisecondOffsets() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
        at: root,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    defer {
        do {
            try fm.removeItem(at: root)
        } catch {
            Issue.record("Could not remove synthetic segment directory")
        }
    }
    let database = try RecallDatabase(
        databaseURL: root.appendingPathComponent("test.db"),
        keyStore: InMemoryKeyStore()
    )
    let media = LazyMediaFiles {
        try EncryptedFileStore(
            dataDirectory: root,
            key: DatabaseKey.random(),
            playbackFolder: root.appendingPathComponent("playback")
        )
    }
    let context = CaptureContext(
        config: RecallConfig(dataDirectory: root),
        hardware: .heavy,
        database: database,
        mediaFiles: media
    )
    let recorder = FrameRecorder(
        context: context,
        source: SilentFrameSource(),
        frontWindow: NoFrontWindowCheck()
    )
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let offsets = [0.0, 2.0, 4.00125, 6.00275, 8.003625, 10.004875, 12.125]
    let expectedMS = [0, 2000, 4001, 6003, 8004, 10005, 12125]
    let end = start.addingTimeInterval(14)
    for (index, offset) in offsets.enumerated() {
        let frame = try SegmentMarker.frame(index, at: start.addingTimeInterval(offset))
        await recorder.handle(CheckedFrame(frame: frame, blockedBy: nil))
    }
    await recorder.saveOpenSegments(endingAt: end)
    let rows = try database.video.frames(from: start, to: end)
    try #require(rows.count == offsets.count)
    let segment = try #require(try database.video.segment(id: rows[0].videoSegmentID))
    let movie = try media.store().decryptToTemporaryFile(segment.file)
    try await SegmentMarker.inspectSamples(AVURLAsset(url: movie), expectedMS: expectedMS)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    for (index, milliseconds) in expectedMS.enumerated() {
        let expected = CMTime(value: Int64(milliseconds), timescale: 1000)
        let control = try await generator.image(at: expected)
        let markers = try SegmentMarker.matches(control.image, index: index)
        let time = control.actualTime
        print(
            "marker=\(index) roundedMS=\(milliseconds) controlTime=\(time.value)/\(time.timescale)"
                + " controlColor=\(markers.color) controlMono=\(markers.mono)"
        )
        #expect(CMTimeCompare(time, expected) == 0)
        #expect(markers.color)
        #expect(markers.mono)
    }
    let queries = RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: root),
        dataDirectory: root,
        mediaFiles: media
    )
    do {
        for (index, row) in rows.enumerated() {
            try #require(row.videoSegmentID == segment.id)
            let id = try #require(row.id)
            let parameters = QueryParameters(["id": String(id), "display": "7"])
            #expect(row.offsetMilliseconds == expectedMS[index])
            let result = try await queries.frameImage(parameters)
            #expect(result.frame.id == id)
            #expect(result.frame.displayID == 7)
            let delta = result.frame.capturedAt.timeIntervalSince(start) - offsets[index]
            #expect(abs(delta) < 0.000001)
            let source = try #require(CGImageSourceCreateWithData(result.jpeg as CFData, nil))
            let jpeg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let output = try SegmentMarker.matches(jpeg, index: index)
            for neighbor in [index - 1, index + 1] where rows.indices.contains(neighbor) {
                let wrong = try SegmentMarker.matches(jpeg, index: neighbor)
                #expect(!wrong.color)
                #expect(!wrong.mono)
            }
            let requested = CMTime(value: Int64(row.offsetMilliseconds), timescale: 1000)
            let decoded = try await generator.image(at: requested)
            let raw = try SegmentMarker.matches(decoded.image, index: index)
            let actual = decoded.actualTime
            let expected = CMTime(value: Int64(expectedMS[index]), timescale: 1000)
            print(
                "marker=\(index) expectedMS=\(expectedMS[index]) storedMS=\(row.offsetMilliseconds)"
                    + " actual=\(actual.value)/\(actual.timescale) captureErrorUS=\(delta * 1_000_000)"
                    + " decodedColor=\(raw.color) decodedMono=\(raw.mono)"
                    + " jpegColor=\(output.color) jpegMono=\(output.mono)"
            )
            #expect(CMTimeCompare(actual, expected) == 0)
            #expect(raw.color)
            #expect(raw.mono)
            #expect(output.color)
            #expect(output.mono)
        }
    } catch {
        await queries.frameCache.deleteAll()
        throw error
    }
    await queries.frameCache.deleteAll()
}
