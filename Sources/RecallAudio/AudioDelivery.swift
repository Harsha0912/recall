import Foundation

struct AudioDelivery: Sendable {
    private struct Spacing: Sendable {
        var gaps = 0.0
        var overlaps = 0.0

        mutating func add(_ difference: Double) {
            if difference > 0 {
                gaps += difference
            } else {
                overlaps -= difference
            }
        }
    }

    private(set) var session = 0
    private var starts = 0
    private var started: ContinuousClock.Instant?
    private var first: ContinuousClock.Instant?
    private var firstDuration: Double?
    private var last: ContinuousClock.Instant?
    private var mediaEnd: Double?
    private var arrival = Spacing()
    private var media = Spacing()
    private var callbacks = 0
    private var missingPTS = 0
    private var pcmErrors = 0
    private var conversionErrors = 0
    private var emptyOutputs = 0
    private var inputSeconds = 0.0
    private var outputSamples = 0

    mutating func begin(session: Int, at time: ContinuousClock.Instant) {
        let count = starts + 1
        self = AudioDelivery()
        starts = count
        self.session = session
        started = time
    }

    mutating func record(
        at time: ContinuousClock.Instant,
        pts: Double,
        input: Double?,
        output: Int?
    ) {
        callbacks += 1
        let previous = last
        last = time
        if previous == nil { first = time }
        if !pts.isFinite { missingPTS += 1 }
        guard let duration = input, duration.isFinite, duration > 0 else {
            pcmErrors += 1
            mediaEnd = nil
            return
        }
        if let previous {
            arrival.add((time - previous) / .seconds(1) - duration)
        } else {
            firstDuration = duration
        }
        if pts.isFinite {
            if let mediaEnd { media.add(pts - mediaEnd) }
            mediaEnd = pts + duration
        } else {
            mediaEnd = nil
        }
        inputSeconds += duration
        guard let output else {
            conversionErrors += 1
            return
        }
        if output == 0 { emptyOutputs += 1 }
        outputSamples += output
    }

    func line(requestedAt: ContinuousClock.Instant, now: ContinuousClock.Instant) -> String {
        func seconds(_ value: Double) -> String { String(format: "%.3f s", value) }
        let started = self.started ?? requestedAt
        let prefix =
            "system audio delivery: \(starts) starts, \(callbacks) callbacks, "
            + "\(seconds((now - requestedAt) / .seconds(1))) elapsed, "
            + "\(seconds((started - requestedAt) / .seconds(1))) before start, "
        guard let first, let last else { return prefix + "waiting for first callback" }
        let firstBuffer = firstDuration.map(seconds) ?? "unknown"
        let output = Double(outputSamples) / Double(AudioChunk.transcriptionSampleRate)
        return prefix
            + "first after \(seconds((first - started) / .seconds(1))), "
            + "first buffer \(firstBuffer), tail \(seconds((now - last) / .seconds(1))), "
            + "arrival gaps \(seconds(arrival.gaps)), overlaps \(seconds(arrival.overlaps)), "
            + "media gaps \(seconds(media.gaps)), overlaps \(seconds(media.overlaps)), "
            + "\(missingPTS) missing PTS, \(pcmErrors) PCM errors, "
            + "\(seconds(inputSeconds)) input, \(seconds(output)) output (\(outputSamples) samples), "
            + "\(conversionErrors) conversion errors, \(emptyOutputs) empty outputs"
    }
}
