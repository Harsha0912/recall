import CoreVideo
import Foundation
import RecallCore

@testable import RecallScreen
@testable import RecallStorage

enum VideoRuns {
    static func context(_ folder: URL, tier: TranscriptionTier) throws -> CaptureContext {
        let key = DatabaseKey.random()
        return CaptureContext(
            config: RecallConfig(dataDirectory: folder, transcriptionTier: tier),
            hardware: .heavy,
            database: try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore()),
            mediaFiles: LazyMediaFiles { try EncryptedFileStore(dataDirectory: folder, key: key) }
        )
    }

    static func recorder(width: Int, height: Int, minutes: Double) async throws {
        let folder = try scratch("video")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try context(folder, tier: .heavy)
        let watch = PeakWatch()
        let before = Usage.of()
        let report = await VisualSpike.runSynthetic(
            context: context,
            minutes: minutes,
            screen: SyntheticScreen(width: width, height: height)
        )
        let after = Usage.of()
        say(
            "video \(width)x\(height) \(f(minutes, 0)) min: before \(f(before.footprint)) MB peak \(f(watch.take())) MB "
                + "after \(f(after.footprint)) MB disk_MB \(f(after.diskWrites - before.diskWrites)) "
                + "logical_MB \(f(after.logicalWrites - before.logicalWrites)) files_MB \(f(Double(report.counts.bytesWritten) / 1e6))"
        )
        for line in report.lines { say("  " + line) }
        watch.stop()
    }

    static func hold(width: Int, height: Int) {
        let screen = SyntheticScreen(width: width, height: height)
        let frames = (0..<20).compactMap { screen.frame(at: Double($0), start: day0) }
        var copy: [Double] = []
        var thumb: [Double] = []
        for frame in frames {
            var start = threadCPU()
            _ = PixelBuffers.copy(frame.pixelBuffer)
            copy.append(threadCPU() - start)
            start = threadCPU()
            _ = LumaThumbnail(pixelBuffer: frame.pixelBuffer)
            thumb.append(threadCPU() - start)
        }
        let bytes = frames.first.map { CVPixelBufferGetDataSize($0.pixelBuffer) } ?? 0
        say("frame \(width)x\(height): MB \(f(Double(bytes) / 1_048_576, 2)) copy_ms \(spread(copy)) thumbnail_ms \(spread(thumb))")
        for wait in [2, 5, 11] {
            let start = Usage.of().footprint
            let held = HeldFrames(maxFramesPerSecond: 1)
            for frame in frames.prefix(wait) { held.add(frame) }
            say("hold \(wait) frames: +\(f(Usage.of().footprint - start)) MB, kept \(held.count)")
            held.reset()
        }
    }
}
