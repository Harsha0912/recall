struct AudioGateCounts: Sendable {
    let quietest: Float
    var frames = 0
    var aboveQuietest = 0
    var detected = 0
    var opened = 0
    var tooShort = 0
    var silent = 0
    var insufficientSpeech = 0
    var discarded = 0
    var emitted = 0
    var checks = 0
    var pending = 0
    var invalidated = 0
    var saveFailures = 0

    mutating func frame(level: Float, speech: Bool) {
        frames += 1
        if level > quietest { aboveQuietest += 1 }
        if speech { detected += 1 }
    }

    var line: String {
        "mic gates: frames \(frames), above quiet threshold \(aboveQuietest), detected \(detected), "
            + "opened \(opened), too short \(tooShort), silent \(silent), "
            + "insufficient speech \(insufficientSpeech), discarded \(discarded), emitted \(emitted), "
            + "checks \(checks), pending \(pending), invalidated \(invalidated), save failures \(saveFailures)"
    }
}
