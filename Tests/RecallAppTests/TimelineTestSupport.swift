import AppKit
import CoreVideo
import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallAudio
@testable import RecallScreen

struct TimelineFixture {
    static let rate = 16_000

    let panel: PanelSearchFixture

    init() throws {
        panel = try PanelSearchFixture()
    }

    var context: CaptureContext { panel.context }
    var start: Date { panel.start }

    func clean() { panel.clean() }

    func moment(
        _ offset: TimeInterval,
        updated: TimeInterval? = nil,
        app: String = "Notes",
        bundleID: String? = nil,
        text: String = "Synthetic planning notes"
    ) throws -> SearchItem {
        let moment = Moment(
            timestamp: start.addingTimeInterval(offset),
            appName: app,
            bundleID: bundleID ?? "test.\(app)",
            windowTitle: "Synthetic",
            text: text,
            source: .accessibility,
            updatedAt: updated.map { start.addingTimeInterval($0) }
        )
        try context.database.moments.insert(moment)
        let stored = try #require(
            try TimelineEvidence.stored(.screen(moment), database: context.database)
        )
        return SearchItem(source: stored, snippet: text, score: 1, foundBy: [.keyword])
    }

    func speech(
        _ offset: TimeInterval,
        length: TimeInterval = 2,
        stream: AudioStream = .mic,
        segment: AudioSegment? = nil,
        text: String = "Synthetic speech"
    ) throws -> SearchItem {
        let saved = try context.database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: segment?.id,
                stream: stream,
                startedAt: start.addingTimeInterval(offset),
                endedAt: start.addingTimeInterval(offset + length),
                speaker: "Speaker 1",
                text: text
            )
        )
        let stored = try #require(
            try TimelineEvidence.stored(.audio(saved), database: context.database)
        )
        return SearchItem(source: stored, snippet: text, score: 1, foundBy: [.keyword])
    }

    static func markedWave(seconds: Int) -> Data {
        var samples: [Int16] = []
        for second in 0..<seconds {
            samples += repeatElement(Int16(1_000 * (second + 1)), count: rate)
        }
        return wave(samples)
    }

    static func wave(_ samples: [Int16]) -> Data {
        var wave = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wave.append(contentsOf: $0) }
        }
        append(UInt32(36 + samples.count * 2))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        append(UInt32(samples.count * 2))
        samples.map(\.littleEndian).withUnsafeBytes { wave.append(contentsOf: $0) }
        return wave
    }

    static func samples(in clip: Data) -> [Int16] {
        clip.withUnsafeBytes { bytes in
            stride(from: 44, to: bytes.count, by: 2).map { offset in
                Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
            }
        }
    }

    func recording(_ offset: TimeInterval, seconds: Int, stream: AudioStream = .mic) throws
        -> AudioSegment
    {
        let wave = Self.markedWave(seconds: seconds)
        let began = start.addingTimeInterval(offset)
        let file = try context.mediaFiles.store().write(
            wave,
            kind: .audio,
            startedAt: began,
            fileExtension: "wav"
        )
        return try context.database.audioSegments.insert(
            AudioSegment(
                stream: stream,
                file: file,
                startedAt: began,
                endedAt: began.addingTimeInterval(TimeInterval(seconds)),
                bytes: wave.count
            )
        )
    }

    @discardableResult
    func frameRows(_ offsets: [TimeInterval], display: UInt32 = 1) throws -> VideoSegment {
        let first = try #require(offsets.min())
        let last = try #require(offsets.max())
        return try context.database.insertVideo(
            VideoSegment(
                displayID: display,
                file: "synthetic-\(UUID().uuidString).mp4",
                startedAt: start.addingTimeInterval(first),
                endedAt: start.addingTimeInterval(last + 1),
                bytes: 0,
                width: 320,
                height: 192
            ),
            frames: offsets.map {
                PendingFrame(
                    capturedAt: start.addingTimeInterval($0),
                    offsetMilliseconds: Int((($0 - first) * 1_000).rounded())
                )
            }
        )
    }

    @discardableResult
    func movie(
        _ offset: TimeInterval,
        first: UInt32,
        second: UInt32,
        copies: [UUID] = []
    ) async throws -> VideoSegment {
        let encoder = try SegmentEncoder(width: 320, height: 192)
        let wroteFirst = try await encoder.append(try Self.solid(first), at: 0)
        let wroteSecond = try await encoder.append(try Self.solid(second), at: 0.75)
        try #require(wroteFirst && wroteSecond)
        let data = try await encoder.finish(at: 1.5)
        let began = start.addingTimeInterval(offset)
        return try SegmentSaver(database: context.database, mediaFiles: context.mediaFiles).save(
            ClosedSegment(
                displayID: 1,
                startedAt: began,
                endedAt: began.addingTimeInterval(1.5),
                width: 320,
                height: 192,
                movie: data,
                frames: [
                    KeptFrame(capturedAt: began, offsetMilliseconds: 0),
                    KeptFrame(capturedAt: began.addingTimeInterval(0.75), offsetMilliseconds: 750),
                ],
                copies: copies
            )
        )
    }

    private static func solid(_ bgra: UInt32) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 192, kCVPixelFormatType_32BGRA, nil, &buffer)
        let frame = try #require(buffer)
        try #require(CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(frame))
        let count = CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame) / 4
        base.initializeMemory(as: UInt32.self, repeating: bgra.littleEndian, count: count)
        return frame
    }

    @MainActor
    static func color(of image: NSImage?) throws -> NSColor {
        let picture = try #require(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: picture)
        let color = bitmap.colorAt(x: picture.width / 2, y: picture.height / 2)
        return try #require(color?.usingColorSpace(.sRGB))
    }
}

@MainActor
final class SilentSounds {
    enum Event: Equatable {
        case play(Int, TimeInterval)
        case stop(Int)
    }

    private(set) var events: [Event] = []
    private(set) var clips: [[Int16]] = []
    var refusesToPlay = false

    final class Sound: TimelineSound {
        let index: Int
        let duration: TimeInterval
        let log: SilentSounds
        private var playing = false

        init(index: Int, duration: TimeInterval, log: SilentSounds) {
            self.index = index
            self.duration = duration
            self.log = log
        }

        func play(from offset: TimeInterval) -> Bool {
            guard !log.refusesToPlay else { return false }
            playing = true
            log.events.append(.play(index, offset))
            return true
        }

        func stop() {
            guard playing else { return }
            playing = false
            log.events.append(.stop(index))
        }
    }

    func make(_ clip: Data) -> any TimelineSound {
        let samples = TimelineFixture.samples(in: clip)
        clips.append(samples)
        return Sound(
            index: clips.count - 1,
            duration: TimeInterval(samples.count) / TimeInterval(TimelineFixture.rate),
            log: self
        )
    }

    var sounding: Set<Int> {
        var active = Set<Int>()
        for event in events {
            switch event {
            case .play(let index, _): active.insert(index)
            case .stop(let index): active.remove(index)
            }
        }
        return active
    }
}

@MainActor
final class TickScript {
    var model: TimelinePlayerModel?
    var step: TimeInterval
    var onTick: ((Int) -> Void)?
    private(set) var times: [Date] = []
    private(set) var count = 0

    init(step: TimeInterval = 0.25) {
        self.step = step
    }

    func tick() async throws -> TimeInterval {
        await Task.yield()
        count += 1
        if let time = model?.place?.time { times.append(time) }
        onTick?(count)
        return step
    }

    func player(_ sounds: SilentSounds) -> TimelinePlayerModel {
        let model = TimelinePlayerModel(
            makeSound: sounds.make,
            gate: PreviewAudioGate(),
            tick: tick
        )
        self.model = model
        return model
    }
}

extension TimelinePlayerModel {
    func allowSound() {
        if let pendingSound { answerSound(pendingSound, .play) }
    }

    func consentToSound() {
        askForSound()
        allowSound()
    }
}

func timelineSource(_ item: SearchItem) throws -> TimelineSource {
    try #require(TimelinePeriod(item)).source
}
