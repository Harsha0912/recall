import CoreMedia
import Foundation
import RecallCore
import VideoToolbox

@testable import RecallScreen
@testable import RecallStorage

enum Steps {
    static func encoder() {
        var list: CFArray?
        VTCopyVideoEncoderList(nil, &list)
        for entry in (list as? [[CFString: Any]]) ?? [] {
            guard (entry[kVTVideoEncoderList_CodecType] as? NSNumber)?.uint32Value == kCMVideoCodecType_HEVC
            else { continue }
            say(
                "encoder id \(entry[kVTVideoEncoderList_EncoderID] ?? "?") "
                    + "hardware \(entry[kVTVideoEncoderList_IsHardwareAccelerated] ?? "absent")"
            )
        }
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 1_280, height: 832, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session
        )
        var value: CFTypeRef?
        if let session {
            withUnsafeMutablePointer(to: &value) {
                _ = VTSessionCopyProperty(
                    session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                    allocator: nil, valueOut: $0
                )
            }
            VTCompressionSessionInvalidate(session)
        }
        say("encoder default status \(status) using_hardware \(value.map { "\($0)" } ?? "unknown")")
    }

    static func videoCPU() throws -> Double {
        try Machine.read().values.filter { Machine.isVideo($0.name) }.reduce(0) { $0 + $1.cpu }
    }

    static func run(width: Int, height: Int) async throws {
        let label = "step \(width)x\(height)"
        for show in Show.allCases {
            let painter = Painter(width: width, height: height, show: show)
            var copy: [Double] = []
            var shrink: [Double] = []
            var compare: [Double] = []
            var last: LumaThumbnail?
            for step in 0..<60 {
                let buffer = painter.next(step)
                var start = threadCPU()
                let copied = PixelBuffers.copy(buffer)
                copy.append(threadCPU() - start)
                guard let copied else { continue }
                start = threadCPU()
                let small = LumaThumbnail(pixelBuffer: copied)
                shrink.append(threadCPU() - start)
                start = threadCPU()
                if let small, let last { _ = small.changedFraction(comparedTo: last, level: 12) }
                compare.append(threadCPU() - start)
                last = small
            }
            let small: [String] = [
                "copy_ms \(spread(copy))", "shrink_ms \(spread(shrink))",
                "compare_ms \(spread(compare, 3))",
            ]
            say("\(label) \(show.rawValue): " + small.joined(separator: " | "))
            for frames in [1, 150] {
                let videoBefore = try videoCPU()
                var before = Usage.of()
                let made = try SegmentEncoder(width: width, height: height)
                let opened = Usage.of().cpu - before.cpu
                before = Usage.of()
                var drawing = 0.0
                for step in 0..<frames {
                    let start = threadCPU()
                    let buffer = painter.next(step)
                    drawing += threadCPU() - start
                    guard let copied = PixelBuffers.copy(buffer) else { continue }
                    _ = try await made.append(copied, at: Double(step) * 2)
                    try await Task.sleep(for: .milliseconds(60))
                }
                let appended = Usage.of().cpu - before.cpu - drawing / 1_000
                before = Usage.of()
                let movie = try await made.finish(at: Double(frames) * 2)
                let finished = Usage.of().cpu - before.cpu
                try await Task.sleep(for: .milliseconds(500))
                let service: Double = (try videoCPU() - videoBefore) * 1_000
                let encoded: [String] = [
                    "\(label) \(show.rawValue) encode \(frames):",
                    "open_ms \(f(opened * 1_000, 2))",
                    "append_total_ms \(f(appended * 1_000, 1))",
                    "finish_ms \(f(finished * 1_000, 2))",
                    "encoder_process_ms \(f(service, 0))",
                    "movie_kB \(movie.count / 1_000)",
                ]
                say(encoded.joined(separator: " "))
            }
        }
    }

    static func save() throws {
        let folder = try scratch("save")
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = try Hours.context(folder)
        let saver = SegmentSaver(database: context.database, mediaFiles: context.mediaFiles)
        for bytes in [200_000, 2_000_000, 10_000_000] {
            var movie = Data(count: bytes)
            movie.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, bytes) }
            var cpu: [Double] = []
            var wall: [Double] = []
            let before = Usage.of()
            for index in 0..<10 {
                let start = Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 300)
                let frames = (0..<150).map {
                    KeptFrame(capturedAt: start.addingTimeInterval(Double($0) * 2), offsetMilliseconds: $0 * 2_000)
                }
                let used = threadCPU()
                let clock = Date()
                _ = try saver.save(
                    ClosedSegment(
                        displayID: 1, startedAt: start, endedAt: start.addingTimeInterval(300),
                        width: 1_280, height: 832, movie: movie, frames: frames
                    )
                )
                cpu.append(threadCPU() - used)
                wall.append(Date().timeIntervalSince(clock) * 1_000)
            }
            let after = Usage.of()
            let logical: Double = (after.logicalWrites - before.logicalWrites) / 10
            let disk: Double = (after.diskWrites - before.diskWrites) / 10
            let saved: [String] = [
                "save movie_kB \(bytes / 1_000): cpu_ms \(spread(cpu))", "wall_ms \(spread(wall))",
                "logical_MB_each \(f(logical, 3)) disk_MB_each \(f(disk, 3))",
            ]
            say(saved.joined(separator: " | "))
        }
    }
}
