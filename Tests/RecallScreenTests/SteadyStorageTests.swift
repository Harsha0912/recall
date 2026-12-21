import AVFoundation
import CoreGraphics
import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallScreen

private enum Pattern: CaseIterable {
    case idle, mixed, changing

    func page(_ second: Int) -> Int {
        switch self {
        case .idle: 0
        case .mixed: second % 60 == 29 ? 511 : second - min(second % 60, 30)
        case .changing: second
        }
    }

    func frame(_ second: Int, on screen: SyntheticScreen) throws -> ScreenFrame {
        let index = page(second)
        let phase = self == .changing ? index * 60 : index
        var frame = try #require(screen.frame(at: Double(phase), start: moment(0)))
        frame.capturedAt = moment(Double(second))
        frame.origin = second.isMultiple(of: 2) ? .snapshot : .stream
        frame.shareApps = VisibleApps(bundleIDs: ["example.editor"], browserWindows: 0)
        let buffer = frame.pixelBuffer
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for row in (frame.height / 2 - 12)..<(frame.height / 2 + 12) {
            for bit in 0..<9 {
                let value: Int32 = index & (1 << bit) == 0 ? 235 : 16
                memset(base + row * stride + bit * 24, value, 24)
            }
        }
        return frame
    }

    func check(_ image: CGImage, second: Int, screen: SyntheticScreen) throws {
        try #require(image.width == screen.width && image.height == screen.height)
        let strip = try #require(
            image.cropping(to: CGRect(x: 0, y: image.height / 2, width: 216, height: 1))
        )
        let canvas = try #require(
            CGContext(
                data: nil,
                width: 216,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 216,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        canvas.draw(strip, in: CGRect(x: 0, y: 0, width: 216, height: 1))
        let bytes = try #require(canvas.data)
        for bit in 0..<9 {
            let value = bytes.load(fromByteOffset: bit * 24 + 12, as: UInt8.self)
            #expect(page(second) & (1 << bit) == 0 ? value > 190 : value < 60)
        }
    }
}

private struct RecordingSize {
    var logical = 0
    var allocated = 0
}

private struct Recording {
    let folder: URL
    let databaseKey = DatabaseKey.random()
    let mediaKey = DatabaseKey.random()
    let screen: SyntheticScreen
    let seconds: Int
    let pattern: Pattern

    var media: LazyMediaFiles {
        LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: mediaKey,
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    }

    func record(baseline: Bool) async throws -> (bytes: Int, wall: Double, cpu: Double) {
        let database = try RecallDatabase.open(
            in: folder,
            keyStore: InMemoryKeyStore(key: databaseKey)
        )
        try database.moments.insert(
            Moment(
                timestamp: moment(0),
                appName: "Editor",
                bundleID: "example.editor",
                windowTitle: "Draft",
                text: "sunflower ledger",
                source: .accessibility
            )
        )
        let context = CaptureContext(
            config: RecallConfig(dataDirectory: folder),
            hardware: .heavy,
            database: database,
            mediaFiles: media
        )
        let recorder = FrameRecorder(
            context: context,
            source: FakeFrameSource(),
            frontWindow: FakeFrontWindow(),
            segmentDuration: 300,
            now: { moment(Double(seconds)) },
            makeEncoder: baseline ? makeHEVCEncoder : nil
        )
        var state = RecordingState()
        state.visualTrial = VisualTrial(steadySampling: true)
        await recorder.apply(state)
        try await recorder.start()
        var drawing = 0.0
        var drawingCPU = 0.0
        let cpu = ProcessUsage.current().cpuSeconds
        let start = ProcessInfo.processInfo.systemUptime
        for second in 0..<seconds {
            let before = ProcessInfo.processInfo.systemUptime
            let thread = ProcessUsage.threadCPUSeconds()
            let frame = try pattern.frame(second, on: screen)
            drawingCPU += ProcessUsage.threadCPUSeconds() - thread
            drawing += ProcessInfo.processInfo.systemUptime - before
            await recorder.handle(frame)
        }
        await recorder.stop()
        let wall = ProcessInfo.processInfo.systemUptime - start - drawing
        let elapsedCPU = ProcessUsage.current().cpuSeconds - cpu - drawingCPU
        let counts = await recorder.frameCounts()
        try #require(counts.kept == seconds && counts.segmentsSaved == 1)
        try #require(await recorder.problemLine() == nil)
        return (counts.bytesWritten, wall, elapsedCPU)
    }

    func samples(_ url: URL, baseline: Bool) async throws -> Int {
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var count = 0
        var keys: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            let samples = CMSampleBufferGetNumSamples(sample)
            if samples == 0 { continue }
            try #require(samples == 1)
            try #require(count < seconds)
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            try #require(time == CMTime(value: Int64(count), timescale: 1))
            let attachments =
                CMSampleBufferGetSampleAttachmentsArray(
                    sample,
                    createIfNecessary: false
                ) as? [[CFString: Any]]
            if attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
                keys.append(count)
            }
            count += 1
        }
        try #require(reader.status == .completed && count == seconds && keys.first == 0)
        let limit = baseline ? 30 : SegmentEncoder.steadyKeyFrameInterval
        for (first, next) in zip(keys, keys.dropFirst() + [count]) {
            #expect(next - first <= limit)
        }
        return keys.count
    }

    func run(baseline: Bool) async throws -> RecordingSize {
        defer { try? FileManager.default.removeItem(at: folder) }
        let measured = try await record(baseline: baseline)
        let disk = try bytesOnDisk()
        let reopened = try RecallDatabase.openExisting(
            in: folder,
            keyStore: InMemoryKeyStore(key: databaseKey)
        )
        let database = try #require(reopened)
        let files = try media.store()
        let end = moment(Double(seconds))
        let rows = try database.video.frames(from: moment(0), to: end)
        try #require(rows.count == seconds)
        #expect(rows.allSatisfy { $0.momentRowID != nil })
        #expect(try database.moments.search("sunflower").count == 1)
        let segments = try database.video.segments(from: moment(0), to: end)
        try #require(segments.count == 1)
        let segment = segments[0]
        #expect(segment.startedAt == moment(0) && segment.endedAt == end)
        #expect(segment.bytes == measured.bytes)
        #expect(try files.folder.url(for: segment.file).fileSize() == segment.bytes)
        let metadata = CoverageRetention.bytes(in: files.folder)
        #expect(metadata > 0)
        let keys = try await samples(files.decryptToTemporaryFile(segment.file), baseline: baseline)
        let coverage = CoverageReader(database: database, files: media)
        let claims = try coverage.coverage(from: moment(0), to: end, displayID: 1)
        let fresh = claims.compactMap { span -> KeptEvidence? in
            guard case .kept(let evidence) = span.answer else { return nil }
            return evidence
        }
        try #require(fresh.count == seconds)
        for (i, row) in rows.enumerated() {
            #expect(row.capturedAt == moment(Double(i)) && row.offsetMilliseconds == i * 1_000)
            #expect(fresh[i].isFresh && fresh[i].capturedAt == row.capturedAt)
            #expect(fresh[i].source == (i.isMultiple(of: 2) ? .snapshot : .stream))
        }
        guard case .allowed(let proof) = try coverage.shareVerdict(for: rows[seconds - 1]) else {
            throw FrameReaderError.unverifiedFrame
        }
        let reader = FrameReader(database: database, files: files)
        var lookups: [Double] = []
        var mismatches = 0
        var ink = 0
        let probes = [0, 28, 29, 30, 31, 50, 58, 59, 60, 61, 89, 119, 179, 239, seconds - 1]
        for index in Set(probes.filter { $0 < seconds }).sorted() {
            let before = ProcessInfo.processInfo.systemUptime
            let image = try await reader.image(of: rows[index])
            lookups.append((ProcessInfo.processInfo.systemUptime - before) * 1_000)
            try pattern.check(image, second: index, screen: screen)
            let text = try textErrors(image, at: index)
            mismatches += text.missed
            ink += text.black
        }
        try #require(ink > 0)
        #expect(mismatches * 100 < ink * 5)
        let movie = try files.read(segment.file, sealedSHA256: proof.sealedSHA256)
        let replay = try await MemoryMovieFrame.image(
            movie: movie,
            offsetMilliseconds: (seconds - 1) * 1_000,
            elapsed: Double(seconds - 1)
        )
        try pattern.check(replay, second: seconds - 1, screen: screen)
        var forged = rows[0]
        forged.offsetMilliseconds = 1_000
        await #expect(throws: FrameReaderError.unverifiedFrame) {
            try await reader.image(of: forged)
        }
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: files.playbackFolder.path).isEmpty
        )
        print(
            "STEADY \(pattern) baseline=\(baseline) \(screen.width)x\(screen.height) "
                + "frames=\(seconds) keys=\(keys) movie=\(measured.bytes) metadata=\(metadata) "
                + "total=\(disk.logical) allocated=\(disk.allocated) missedInk=\(mismatches)/\(ink) "
                + "encodeSaveMS=\(measured.wall * 1_000) cpuMS=\(measured.cpu * 1_000) "
                + "readMS=\(lookups.map { Int($0.rounded()) })"
        )
        return disk
    }

    private func textErrors(_ image: CGImage, at second: Int) throws -> (missed: Int, black: Int) {
        let original = try pattern.frame(second, on: screen).pixelBuffer
        try #require(CVPixelBufferLockBaseAddress(original, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(original, .readOnly) }
        let pixels = try #require(CVPixelBufferGetBaseAddressOfPlane(original, 0))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(original, 0)
        let rect = CGRect(x: 0, y: 0, width: min(800, screen.width), height: 64)
        let lines = try #require(image.cropping(to: rect))
        let canvas = try #require(
            CGContext(
                data: nil,
                width: lines.width,
                height: lines.height,
                bitsPerComponent: 8,
                bytesPerRow: lines.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        canvas.draw(lines, in: rect)
        let decoded = try #require(canvas.data)
        var black = 0
        var missed = 0
        for y in 0..<lines.height {
            for x in 0..<lines.width
            where pixels.load(fromByteOffset: y * stride + x, as: UInt8.self) < 64 {
                black += 1
                if decoded.load(fromByteOffset: y * lines.width + x, as: UInt8.self) >= 128 {
                    missed += 1
                }
            }
        }
        return (missed, black)
    }

    private func bytesOnDisk() throws -> RecordingSize {
        let files = try #require(
            FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        )
        var total = RecordingSize()
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: [
                .fileSizeKey, .fileAllocatedSizeKey, .isRegularFileKey,
            ])
            guard values.isRegularFile == true else { continue }
            total.logical += try #require(values.fileSize)
            total.allocated += try #require(values.fileAllocatedSize)
        }
        return total
    }
}

@Test func steadyMoviesKeepEverySampleAndReopenAtTheExactTime() async throws {
    let mode = ProcessInfo.processInfo.environment["RECALL_MEASURE_STEADY_STORAGE"]
    let full = mode == "1"
    let screen =
        full ? SyntheticScreen(width: 1728, height: 1116) : SyntheticScreen(width: 640, height: 400)
    for pattern in Pattern.allCases {
        var sizes: [Bool: RecordingSize] = [:]
        for baseline in [true, false] {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("steady-storage-\(UUID().uuidString)")
            let recording = Recording(
                folder: folder,
                screen: screen,
                seconds: full || mode == "compact" ? 300 : 63,
                pattern: pattern
            )
            sizes[baseline] = try await recording.run(baseline: baseline)
        }
        if pattern == .idle {
            let before = try #require(sizes[true])
            let after = try #require(sizes[false])
            #expect(after.logical < before.logical)
            #expect(after.allocated < before.allocated)
        }
    }
}
