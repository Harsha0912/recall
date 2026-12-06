import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import RecallScreen
import RecallStorage
import UniformTypeIdentifiers

enum VideoBench {
    static func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            PixelFormat.screen,
            attributes as CFDictionary,
            &buffer
        )
        return buffer
    }

    static func paint(_ buffer: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            if frame == 0 {
                for row in 0..<height {
                    let value: UInt8 = plane == 0 ? UInt8(40 + (row / 24 % 2) * 160) : 128
                    memset(bytes + row * rowBytes, Int32(value), rowBytes)
                }
            }
            if plane == 0 {
                let top = (frame * 37) % max(1, height - 200)
                for row in top..<min(height, top + 200) {
                    let line = bytes + row * rowBytes
                    for column in stride(from: 0, to: min(rowBytes, 1_200), by: 1) {
                        line[column] = UInt8((column &+ row &* 3 &+ frame &* 11) & 0xff)
                    }
                }
            }
        }
    }

    static func makeWriter(width: Int, height: Int, collector: Collector) throws -> (
        AVAssetWriter, AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor
    ) {
        let writer = AVAssetWriter(contentType: UTType.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: 60, preferredTimescale: 1_000)
        writer.initialSegmentStartTime = .zero
        writer.delegate = collector
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoQualityKey: 0.6,
                    AVVideoMaxKeyFrameIntervalDurationKey: 30.0,
                    AVVideoAllowFrameReorderingKey: false,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: nil
        )
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.featureUnsupported) }
        writer.startSession(atSourceTime: .zero)
        return (writer, input, adaptor)
    }

    final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        var data = Data()
        let lock = NSLock()

        func assetWriter(
            _ writer: AVAssetWriter,
            didOutputSegmentData segmentData: Data,
            segmentType: AVAssetSegmentType,
            segmentReport: AVAssetSegmentReport?
        ) {
            lock.withLock { data.append(segmentData) }
        }
    }

    static func run(scratch: URL, fps: Double) async throws {
        print("== Visual record (frames at \(fps) per second)")
        let windows = measure("CGWindowListCopyWindowInfo (CaptureGate, per frame)", calls: 100) {
            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            _ = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
        }
        report(windows, every: 1 / fps)
        for (width, height) in [(3456, 2234), (1728, 1116)] {
            guard let first = makeBuffer(width: width, height: height),
                let second = makeBuffer(width: width, height: height)
            else {
                print("could not make pixel buffers")
                return
            }
            paint(first, frame: 0)
            paint(second, frame: 0)
            paint(second, frame: 1)
            var thumbnail: LumaThumbnail?
            report(
                try measure("LumaThumbnail \(width)x\(height)", calls: 50) {
                    thumbnail = LumaThumbnail(pixelBuffer: first)
                },
                every: 1 / fps
            )
            guard let one = thumbnail, let two = LumaThumbnail(pixelBuffer: second) else {
                continue
            }
            report(
                try measure("LumaThumbnail.changedFraction", calls: 500) {
                    _ = two.changedFraction(comparedTo: one, level: 12)
                },
                every: 1 / fps
            )

            let frames = 60
            let collector = Collector()
            let setupStart = Clock.processCPU()
            let (writer, input, adaptor) = try makeWriter(
                width: width,
                height: height,
                collector: collector
            )
            let setupCPU = Clock.processCPU() - setupStart
            var buffers: [CVPixelBuffer] = []
            for index in 0..<frames {
                guard let buffer = makeBuffer(width: width, height: height) else { continue }
                paint(buffer, frame: 0)
                paint(buffer, frame: index)
                buffers.append(buffer)
            }
            let encode = try await measureAsync(
                "HEVC append \(width)x\(height), in process",
                calls: frames
            ) {
                let index = Int.random(in: 0..<buffers.count)
                for _ in 0..<400 where !input.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(5))
                }
                appendCount += 1
                _ = adaptor.append(
                    buffers[index],
                    withPresentationTime: CMTime(value: CMTimeValue(appendCount), timescale: 1)
                )
            }
            report(encode, every: 1 / fps)
            let finishStart = Clock.processCPU()
            input.markAsFinished()
            writer.endSession(
                atSourceTime: CMTime(value: CMTimeValue(appendCount + 1), timescale: 1)
            )
            await writer.finishWriting()
            let finishCPU = Clock.processCPU() - finishStart
            let movie = collector.lock.withLock { collector.data }
            print(
                String(
                    format:
                        "  writer setup %.1f ms cpu, finish %.1f ms cpu, %d frames -> %.1f MB (%@)",
                    setupCPU * 1_000,
                    finishCPU * 1_000,
                    frames,
                    Double(movie.count) / 1e6,
                    writer.status == .completed ? "completed" : "status \(writer.status.rawValue)"
                )
            )
            appendCount = 0

            let folder = scratch.appendingPathComponent("media-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            var random = SystemRandomNumberGenerator()
            let key = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &random) })
            let store = try EncryptedFileStore(dataDirectory: folder, key: key)
            report(
                try measure(
                    String(
                        format: "EncryptedFileStore.write %.1f MB segment",
                        Double(movie.count) / 1e6
                    ),
                    calls: 5
                ) {
                    _ = try store.write(
                        movie,
                        kind: .video,
                        startedAt: Date(),
                        fileExtension: "mp4"
                    )
                },
                every: 300
            )
        }
    }

    nonisolated(unsafe) static var appendCount = 0
}
