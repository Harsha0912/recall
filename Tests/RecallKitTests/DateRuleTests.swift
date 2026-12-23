import Foundation
import RecallCore
import Testing

@testable import RecallKit

private let day: TimeInterval = 24 * 60 * 60
private let hour: TimeInterval = 60 * 60

private struct RuledApp {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-date-rule-\(UUID().uuidString)")
    let truth = Date(timeIntervalSince1970: 1_800_000_000)
    let policy: RetentionPolicy
    var real: TimeInterval = 0
    var off: TimeInterval = 0
    private var steady = CleanupDates.Steady.now
    private var dates: CleanupDates
    private var timer = CleanupTimer()

    init(videoDays: Int) throws {
        policy = RetentionPolicy(videoDays: videoDays, audioDays: 30, textDays: 90)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        dates = CleanupDates(dataDirectory: folder)
        try passes(5)
    }

    var clock: Date { truth.addingTimeInterval(real + off) }
    var jump: DateJump? { timer.jump }

    @discardableResult
    mutating func passes(_ time: TimeInterval) throws -> Bool {
        real += time
        steady += .seconds(time)
        guard let turn = timer.start(now: clock) else { return false }
        let recorded = truth.addingTimeInterval(-hour)
        let found = try dates.check(
            now: clock,
            steady: steady,
            asksAfter: policy.asksAfterJump,
            newestRecording: { min($0, recorded) }
        )
        return timer.mayClean(turn, after: found, now: clock)
    }

    mutating func minutes(_ count: Int) throws -> Bool {
        var ran = false
        for _ in 0..<count where try passes(60) { ran = true }
        return ran
    }

    mutating func isClosed(for time: TimeInterval) {
        real += time
        dates = CleanupDates(dataDirectory: folder)
        timer = CleanupTimer()
    }

    mutating func confirms() -> Bool {
        guard let jump, jump.asks else { return false }
        let accepted = dates.confirm(jump, now: clock, steady: steady)
        timer.answered(accepted)
        return accepted
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

enum DateState: CaseIterable, Sendable {
    case trusted, aLittleAhead, waiting, asking, believed, confirmed, behind, wokenWrong
    case waitingAfterRestart, askingAfterRestart, believedAfterRestart, behindAfterRestart
    case closedWhileWaiting, closedWhileAsking, closedWhileBelieved, closedWhileBehind

    fileprivate func enter(_ app: inout RuledApp) throws {
        switch self {
        case .trusted: break
        case .aLittleAhead: app.off = 1.5 * day
        case .waiting, .waitingAfterRestart, .closedWhileWaiting: app.off = 5 * day
        case .believed, .believedAfterRestart, .closedWhileBelieved: app.off = 6.9 * day
        case .asking, .askingAfterRestart, .closedWhileAsking, .confirmed: app.off = 365 * day
        case .behind, .behindAfterRestart, .closedWhileBehind: app.off = -20 * day
        case .wokenWrong:
            app.off = 5 * day
            try app.passes(3 * day)
        }
        try app.passes(5)
        switch self {
        case .believed, .believedAfterRestart, .closedWhileBelieved:
            let ran = try app.minutes(1_450)
            #expect(ran)
        case .confirmed:
            let accepted = app.confirms()
            #expect(accepted)
        default: _ = try app.minutes(90)
        }
        switch self {
        case .waitingAfterRestart, .askingAfterRestart, .believedAfterRestart, .behindAfterRestart:
            app.isClosed(for: 300)
            try app.passes(5)
        case .closedWhileWaiting, .closedWhileAsking, .closedWhileBelieved, .closedWhileBehind:
            app.isClosed(for: 300)
        default: break
        }
    }
}

@Test(arguments: DateState.allCases, [3.0, 6.9, 8.8, 300])
func aDatePutRightFromAnyStateIsTrustedAndTheNextJumpWaits(
    state: DateState,
    next: Double
) throws {
    for right in [5, 3 * hour, 26 * hour] {
        var app = try RuledApp(videoDays: 14)
        defer { app.remove() }
        try state.enter(&app)
        app.off = 0
        try app.passes(5)
        if app.jump?.asks == true {
            let accepted = app.confirms()
            #expect(accepted)
        }
        if right > hour {
            _ = try app.minutes(20)
            #expect(app.jump == nil)
            for _ in 0..<Int(right / hour) { try app.passes(hour) }
        }

        app.off = next * day
        let ran = try app.minutes(1_435)
        #expect(!ran)
        #expect(app.jump?.wait == (next > 7 ? .anAnswer : .aDay))
        let later = try app.minutes(15)
        #expect(later == (next <= 7))
    }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private struct DateRule {
    let asksAfter: TimeInterval
    var believed: TimeInterval = 0
    var shown: TimeInterval = 0
    var jumpedAt: TimeInterval = -10 * day

    var ahead: TimeInterval { shown - believed }

    mutating func sees(_ off: TimeInterval, at real: TimeInterval) {
        if off > shown { jumpedAt = real }
        shown = off
        believed = min(believed, off)
        if ahead <= 2 * day, real - jumpedAt >= day { believed = off }
    }

    func allowsCleanup(at real: TimeInterval) -> Bool {
        ahead <= 2 * day || ahead <= asksAfter && real - jumpedAt >= day - 60
    }
}

@Test(arguments: 0..<8)
func noCleanupComesSoonerThanTheRuleAllows(group: Int) throws {
    let first: Int = group * 20
    try followTheRule(seeds: first..<first + 20)
}

private func followTheRule(seeds: Range<Int>) throws {
    var cleanups = 0
    var held = 0
    for seed in seeds {
        var dice = Dice(state: UInt64(seed) &* 104_729 &+ 11)
        let videoDays = Bool.random(using: &dice) ? 7 : 14
        var app = try RuledApp(videoDays: videoDays)
        defer { app.remove() }
        var rule = DateRule(asksAfter: (videoDays < 14 ? 3 : 7) * day)
        var steps: [String] = []
        for _ in 0..<Int.random(in: 4...16, using: &dice) {
            let gap = pow(10, Double.random(in: 1.5...5.7, using: &dice))
            let closed = Int.random(in: 0..<3, using: &dice) == 0
            var off = app.off
            if Int.random(in: 0..<4, using: &dice) == 0 {
                let wrong = Double.random(in: -4...12, using: &dice) * day
                off = Bool.random(using: &dice) ? 0 : wrong
            }
            let looksNormal =
                off != app.off
                && [app.off, rule.believed].contains { off > $0 && gap + off - $0 <= 2 * day }
            if closed {
                app.isClosed(for: gap)
                if looksNormal { try app.passes(60) }
            }
            app.off = off
            let open = Int(pow(10, Double.random(in: 0...3.3, using: &dice)))
            let kind = closed ? "closed" : "gap"
            steps.append("\(kind) \(gap / hour) h, off \(off / day), \(open) min")
            for minute in 0..<open {
                let ran = try app.passes(minute == 0 && !closed ? gap : 60)
                rule.sees(app.off, at: app.real)
                if ran {
                    cleanups += 1
                    let allowed = rule.allowsCleanup(at: app.real)
                    #expect(allowed, "seed \(seed), minute \(minute): \(steps)")
                    if rule.ahead > 2 * day { rule.believed = app.off }
                } else if rule.ahead > 2 * day {
                    held += 1
                }
                if Int.random(in: 0..<4_000, using: &dice) == 0, app.confirms() {
                    rule.believed = app.off
                }
            }
        }
    }
    #expect(cleanups > 0 && held > 0)
}
