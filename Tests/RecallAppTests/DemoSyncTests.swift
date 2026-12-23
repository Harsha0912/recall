import AVFoundation
import Foundation
import RecallAudio
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallApp
@testable import RecallScreen

private let origin = Date(timeIntervalSinceReferenceDate: 0)
private let rate = AudioChunk.transcriptionSampleRate
private let speech = ProcessInfo.processInfo.environment["RECALL_DEMO_SPEECH"] == "1"

private struct Step {
    let ms: Int
    let display: UInt32
    let window: String
    let cursor: CGPoint
    var region: CGRect?
    let mic: String
    let system: String

    func words(_ route: AudioStream) -> String { route == .mic ? mic : system }
}

private let steps = [
    Step(
        ms: 1000,
        display: 1,
        window: "Notes",
        cursor: CGPoint(x: 100, y: 80),
        region: CGRect(x: 90, y: 70, width: 40, height: 20),
        mic: "open atlas",
        system: "ready"
    ),
    Step(
        ms: 3000,
        display: 1,
        window: "Preview",
        cursor: CGPoint(x: 220, y: 60),
        region: CGRect(x: 200, y: 50, width: 70, height: 40),
        mic: "check map",
        system: "confirmed"
    ),
    Step(
        ms: 5000,
        display: 2,
        window: "Slides",
        cursor: CGPoint(x: 50, y: 90),
        region: CGRect(x: 40, y: 80, width: 60, height: 30),
        mic: "next slide",
        system: "done"
    ),
]

private enum SpeechError: Error { case timeout }

private func clip(_ words: String, index: Int, in directory: URL) throws -> [Float] {
    if !speech {
        return (0..<4000).map { Float(sin(Double($0 + 1) * Double(index + 1) * 0.1)) / 2 }
    }
    let url = directory.appendingPathComponent("cue-\(index).wav")
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    task.arguments = [
        "-o", url.path, "-v", "Samantha", "-r", "220", "--data-format=LEI16@16000", words,
    ]
    let finished = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in finished.signal() }
    try task.run()
    if finished.wait(timeout: .now() + .seconds(longestWait)) == .timedOut {
        if task.isRunning { task.terminate() }
        if finished.wait(timeout: .now() + 1) == .timedOut && task.isRunning {
            kill(task.processIdentifier, SIGKILL)
            try #require(finished.wait(timeout: .now() + .seconds(longestWait)) == .success)
        }
        throw SpeechError.timeout
    }
    try #require(task.terminationStatus == 0)
    let file = try AVAudioFile(forReading: url)
    try #require(file.processingFormat.channelCount == 1)
    try #require(file.processingFormat.sampleRate == Double(rate))
    let buffer = try #require(
        AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(file.length)
        )
    )
    var samples = [Float]()
    while samples.count < file.length {
        try file.read(into: buffer)
        try #require(buffer.frameLength > 0)
        let channel = try #require(buffer.floatChannelData)
        samples.append(
            contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength))
        )
    }
    let start = try #require(samples.firstIndex { abs($0) > 0.02 })
    return Array(samples[start...])
}

private func write(_ samples: [Float], to url: URL) throws {
    let format = try #require(
        AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)
    )
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = try #require(
        AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
    )
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.floatChannelData)
    channel[0].update(from: samples, count: samples.count)
    try file.write(from: buffer)
}

private typealias Clips = [String: [Float]]

private func identify(_ samples: ArraySlice<Float>, from clips: Clips) throws -> String {
    let matches = clips.filter { _, reference in
        samples.count >= reference.count
            && zip(samples, reference).allSatisfy { abs($0 - $1) < 0.0001 }
    }
    try #require(matches.count == 1)
    return try #require(matches.keys.first)
}

private func scan(_ samples: [Float], clips: Clips, segment: AudioSegment) throws
    -> [TranscriptRecord]
{
    var records = [TranscriptRecord]()
    var head = 0
    while let onset = samples[head...].firstIndex(where: { abs($0) > 0.01 }) {
        let words = try identify(samples[onset...], from: clips)
        head = onset + (try #require(clips[words])).count
        records.append(
            TranscriptRecord(
                audioSegmentID: segment.id,
                stream: segment.stream,
                startedAt: segment.startedAt.addingTimeInterval(Double(onset) / Double(rate)),
                endedAt: segment.startedAt.addingTimeInterval(Double(head) / Double(rate)),
                text: words
            )
        )
    }
    return records
}

private func makeTrack(_ route: AudioStream, clips: Clips, delay: Int) throws -> [Float] {
    var track = [Float](repeating: 0, count: rate * 8)
    for step in steps {
        let pcm = try #require(clips[step.words(route)])
        try #require(pcm.count < rate * 2)
        let start = (step.ms + delay) * rate / 1000
        track.replaceSubrange(start..<(start + pcm.count), with: pcm)
    }
    return track
}

private func screenIssues(at time: Date, frames: [FrameRecord], scenes: [Step], expected: Step)
    throws -> [String]
{
    let visible = MomentDetailTimeline.frames(frames, near: time)
    #expect(visible.map(\.capturedAt) == visible.map(\.capturedAt).sorted())
    guard
        let frame = visible.min(by: {
            abs($0.capturedAt.timeIntervalSince(time)) < abs($1.capturedAt.timeIntervalSince(time))
        })
    else { return ["missing frame"] }
    let scene = scenes[Int(try #require(frame.id))]
    let elapsed = frame.capturedAt.timeIntervalSince(origin)
    let offset = Int((elapsed * 1000).rounded()) - expected.ms
    var issues = [String]()
    if offset != 16 { issues.append("frame timing") }
    let presentation = SegmentEncoder.presentationTime(elapsed)
    do {
        let position = try ExactFrameImage.position(
            milliseconds: frame.offsetMilliseconds,
            elapsed: elapsed,
            scale: presentation.timescale
        )
        #expect(position == presentation)
    } catch FrameReaderError.unverifiedFrame {
        issues.append("movie offset")
    }
    if visible.contains(where: { $0.displayID != expected.display }) { issues.append("display") }
    if scene.window != expected.window { issues.append("window") }
    if scene.cursor != expected.cursor { issues.append("cursor") }
    if scene.region != expected.region {
        issues.append(scene.region == nil ? "missing selection" : "selection")
    }
    print(
        "demoSync display=\(frame.displayID) window=\(scene.window) offsetMS=\(offset) issues=\(issues)"
    )
    return issues
}

private func checkCorrection(_ record: TranscriptRecord, segment: AudioSegment, duration: Double)
    throws
{
    var revision = record
    revision.text = "wrong words"
    let initial = try #require(
        MomentDetailTimeline.audioRange(record: revision, segment: segment, duration: duration)
    )
    revision.text = record.text
    #expect(
        MomentDetailTimeline.audioRange(record: revision, segment: segment, duration: duration)
            == initial
    )
    revision.stream = segment.stream == .mic ? .system : .mic
    #expect(
        MomentDetailTimeline.audioRange(record: revision, segment: segment, duration: duration)
            == nil
    )
}

@MainActor private func replay(
    _ route: AudioStream,
    clips: Clips,
    frames: [FrameRecord],
    in directory: URL
) throws {
    let delay = route == .mic ? 12 : -8
    let url = directory.appendingPathComponent("\(route.rawValue).wav")
    let track = try makeTrack(route, clips: clips, delay: delay)
    try autoreleasepool { try write(track, to: url) }
    let decoded = try AudioFileReader.samples(from: url)
    try #require(decoded.count == track.count)
    let duration = Double(decoded.count) / Double(rate)
    let segment = AudioSegment(
        id: route == .mic ? 1 : 2,
        stream: route,
        file: url.lastPathComponent,
        startedAt: origin,
        endedAt: origin.addingTimeInterval(duration),
        bytes: decoded.count * 4
    )
    let records = try scan(decoded, clips: clips, segment: segment)
    let expected = steps.map { $0.words(route) }
    try #require(records.map(\.text) == expected)
    try checkCorrection(records[1], segment: segment, duration: duration)
    let model = MomentDetailModel()
    defer { model.stop() }
    for order in [[0, 1, 2], [2, 0, 1, 2]] {
        for index in order {
            let step = steps[index]
            let range = try #require(
                MomentDetailTimeline.audioRange(
                    record: records[index],
                    segment: segment,
                    duration: duration
                )
            )
            model.audioRange = range
            model.seek(to: Double(step.ms - 100) / 1000)
            let sample = Int((model.position * Double(rate)).rounded())
            let words = try identify(decoded.dropFirst(sample), from: clips)
            #expect(words == expected[index])
            let offset = Int((model.position * 1000).rounded()) - step.ms
            #expect(offset == delay)
            print("demoSync route=\(route.rawValue) cue=\(words) offsetMS=\(offset)")
            let instant = origin.addingTimeInterval(model.position)
            let issues = try screenIssues(
                at: instant,
                frames: frames,
                scenes: steps,
                expected: step
            )
            #expect(issues.isEmpty)
        }
    }
    var damaged = decoded
    let start = Int((records[1].startedAt.timeIntervalSince(origin) * Double(rate)).rounded())
    let end = Int((records[1].endedAt.timeIntervalSince(origin) * Double(rate)).rounded())
    damaged.replaceSubrange(start..<end, with: repeatElement(Float.zero, count: end - start))
    let surviving = try scan(damaged, clips: clips, segment: segment).map(\.text)
    #expect(surviving == [expected[0], expected[2]])
    print("demoSync route=\(route.rawValue) removed=\(expected[1]) remaining=\(surviving)")
}

@Test func demoSync() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    var clips = Clips()
    for (index, words) in steps.flatMap({ [$0.mic, $0.system] }).enumerated() {
        clips[words] = try clip(words, index: index, in: directory)
    }
    let frames = steps.enumerated().map { index, step in
        FrameRecord(
            id: Int64(index),
            capturedAt: origin.addingTimeInterval(Double(step.ms + 16) / 1000),
            displayID: step.display,
            videoSegmentID: Int64(step.display),
            offsetMilliseconds: step.ms + 16
        )
    }
    for route in AudioStream.allCases {
        try await replay(route, clips: clips, frames: Array(frames.reversed()), in: directory)
    }
    func control(_ index: Int, frames input: [FrameRecord], scenes: [Step]) throws -> [String] {
        try screenIssues(
            at: frames[index].capturedAt,
            frames: input,
            scenes: scenes,
            expected: steps[index]
        )
    }
    var incomplete = steps
    incomplete[1].region = nil
    let missing = try control(1, frames: frames, scenes: incomplete)
    #expect(missing == ["missing selection"])
    var misplaced = frames
    misplaced[2].displayID = 1
    let wrong = try control(2, frames: misplaced, scenes: steps)
    #expect(wrong == ["display"])
    var shifted = frames
    shifted[0].capturedAt.addTimeInterval(0.25)
    shifted[0].offsetMilliseconds += 250
    let timing = try control(0, frames: shifted, scenes: steps)
    #expect(timing == ["frame timing"])
    var wrongOffset = frames
    wrongOffset[1].offsetMilliseconds += 250
    let position = try control(1, frames: wrongOffset, scenes: steps)
    #expect(position == ["movie offset"])
}
