import Foundation
import RecallCore

public enum AudioDrop: String, CaseIterable, Comparable, Sendable {
    case guardPlaying = "guard playing"
    case listChange = "list change"
    case readFailed = "read failed"
    case pulse = "pulse"
    case windowEvent = "window event"
    case surveyLoud = "survey loud"
    case surveyFailed = "survey failed"
    case silenced = "silenced by a rule"
    case settling = "filter settling"
    case holdFull = "hold full"
    case away = "away"
    case stopped = "stopped"

    public static func < (lhs: AudioDrop, rhs: AudioDrop) -> Bool {
        allCases.firstIndex(of: lhs) ?? 0 < allCases.firstIndex(of: rhs) ?? 0
    }
}

struct AudioTally: Equatable, Sendable {
    var received: TimeInterval = 0
    var released: TimeInterval = 0
    var drops: [AudioDrop: TimeInterval] = [:]

    var dropped: TimeInterval { drops.values.reduce(0, +) }

    mutating func add(_ other: AudioTally) {
        received += other.received
        released += other.released
        drops.merge(other.drops, uniquingKeysWith: +)
    }

    var mainDrop: AudioDrop? {
        drops.filter { $0.value > 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f s", value)
    }

    static func dropList(_ drops: [AudioDrop: TimeInterval]) -> String {
        drops.keys.sorted().compactMap { reason in
            drops[reason].flatMap { $0 > 0 ? "\(reason.rawValue) \(seconds($0))" : nil }
        }
        .joined(separator: ", ")
    }

    func sampleBalance(held: TimeInterval) -> String {
        let rate = AudioChunk.transcriptionSampleRate
        let prefix = "system audio balance: rounded samples at \(rate) Hz, "
        let unavailable = prefix + "unavailable"
        func samples(_ seconds: TimeInterval) -> Int64? {
            let value = seconds * Double(rate)
            guard value.isFinite, value >= 0, value.ulp <= 0.01,
                abs(value - value.rounded()) <= 0.01
            else {
                return nil
            }
            return Int64(exactly: value.rounded())
        }
        guard let input = samples(received), let output = samples(released),
            let waiting = samples(held), let lost = samples(dropped)
        else { return unavailable }
        var reasons: [String] = []
        var sum: Int64 = 0
        for reason in AudioDrop.allCases {
            guard let count = samples(drops[reason] ?? 0) else { return unavailable }
            sum += count
            reasons.append("\(reason.rawValue) \(count)")
        }
        guard sum == lost else { return unavailable }
        let delta = input - output - waiting - lost
        return prefix + "received \(input), released \(output), held \(waiting), dropped \(lost), "
            + "delta \(delta) (" + reasons.joined(separator: ", ") + ")"
    }

    func summary(held: TimeInterval?, silenced: [AudioDrop: TimeInterval] = [:]) -> String {
        var parts = ["\(Self.seconds(received)) received"]
        if let held { parts.append("\(Self.seconds(held)) held") }
        parts.append("\(Self.seconds(released)) released")
        let list = Self.dropList(drops)
        parts.append(list.isEmpty ? "none dropped" : "\(Self.seconds(dropped)) dropped (\(list))")
        let shown = silenced.filter { $0.value >= 0.05 }
        let quiet = Self.dropList(shown)
        if !quiet.isEmpty {
            let total = shown.values.reduce(0, +)
            parts.append("\(Self.seconds(total)) with every app left out (\(quiet))")
        }
        return parts.joined(separator: ", ")
    }
}

final class AudioHoldLedger: @unchecked Sendable {
    static let logInterval: Duration = .seconds(1)
    static let recentWindow: Duration = .seconds(30)

    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private let write: @Sendable (String) -> Void
    private var total = AudioTally()
    private var pending = AudioTally()
    private var recent: [(at: ContinuousClock.Instant, tally: AudioTally)] = []
    private var startedAt: ContinuousClock.Instant?
    private var lastLog: ContinuousClock.Instant?
    private var silencedFor: [AudioDrop: Duration] = [:]
    private var silent: (reason: AudioDrop, since: ContinuousClock.Instant)?
    let surveys: SurveyWatch

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        write: @escaping @Sendable (String) -> Void = { line in
            AudioLog.logger.log("\(line, privacy: .public)")
        }
    ) {
        self.now = now
        self.write = write
        surveys = SurveyWatch(name: "system audio", now: now, write: write)
    }

    var snapshot: AudioTally { lock.withLock { total } }

    var silencedSeconds: [AudioDrop: TimeInterval] {
        let time = now()
        return lock.withLock {
            var all = silencedFor
            if let silent {
                all[silent.reason, default: .zero] += time - silent.since
            }
            return all.mapValues {
                Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18
            }
        }
    }

    func leavingOutEverything(because reason: AudioDrop?) {
        let time = now()
        let line: String? = lock.withLock {
            guard silent?.reason != reason else { return nil }
            var ended: String?
            if let silent {
                let lasted = time - silent.since
                silencedFor[silent.reason, default: .zero] += lasted
                ended =
                    "system audio: every app was left out for "
                    + "\(SurveyTimes.seconds(lasted)) (\(silent.reason.rawValue))"
            }
            silent = reason.map { ($0, time) }
            return ended
        }
        if let line { write(line) }
    }

    func restart() {
        let time = now()
        lock.withLock {
            total = AudioTally()
            pending = AudioTally()
            recent = []
            startedAt = time
            lastLog = nil
            silencedFor = [:]
            silent = nil
        }
        surveys.restart()
    }

    func received(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        var tally = AudioTally()
        tally.received = seconds
        add(tally)
    }

    func released(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        var tally = AudioTally()
        tally.released = seconds
        add(tally)
    }

    func dropped(_ reason: AudioDrop, _ seconds: TimeInterval) {
        dropped([reason: seconds])
    }

    func dropped(_ drops: [AudioDrop: TimeInterval]) {
        let kept = drops.filter { $0.value > 0 }
        guard !kept.isEmpty else { return }
        var tally = AudioTally()
        tally.drops = kept
        add(tally)
    }

    func savingNothing() -> String? {
        let time = now()
        return lock.withLock {
            guard let startedAt, time - startedAt >= Self.recentWindow else { return nil }
            var window = AudioTally()
            for entry in recent where time - entry.at <= Self.recentWindow {
                window.add(entry.tally)
            }
            guard window.released == 0 else { return nil }
            guard window.received > 0 else { return "no system audio arrived" }
            guard let main = window.mainDrop else { return "nothing released yet" }
            return "mostly \(main.rawValue)"
        }
    }

    private func add(_ tally: AudioTally) {
        let time = now()
        let line: String? = lock.withLock {
            total.add(tally)
            pending.add(tally)
            if let last = recent.last, time - last.at < .seconds(1) {
                recent[recent.count - 1].tally.add(tally)
            } else {
                recent.append((time, tally))
                recent.removeAll { time - $0.at > Self.recentWindow + .seconds(1) }
            }
            if let lastLog, time - lastLog < Self.logInterval { return nil }
            lastLog = time
            defer { pending = AudioTally() }
            return "system audio hold: " + pending.summary(held: nil)
        }
        if let line { write(line) }
    }
}
