import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private func at(_ seconds: Double) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func moment(
    _ start: Double,
    to end: Double? = nil,
    bundle: String,
    url: String? = nil
) -> Moment {
    Moment(
        timestamp: at(start),
        appName: bundle,
        bundleID: bundle,
        windowTitle: "",
        url: url,
        text: "",
        source: .accessibility,
        updatedAt: end.map(at)
    )
}

private func speech(
    _ start: Double,
    _ end: Double,
    stream: AudioStream = .system
) -> TranscriptRecord {
    TranscriptRecord(stream: stream, startedAt: at(start), endedAt: at(end), text: "hello")
}

private let zoom = "us.zoom.xos"
private let chrome = "com.google.Chrome"
private let slack = "com.tinyspeck.slackmacgap"
private let teams = "com.microsoft.teams2"
private let faceTime = "com.apple.FaceTime"

@Test func aZoomCallWithSpeechIsOneSpan() {
    let moments = [moment(0, to: 60, bundle: zoom), moment(120, to: 600, bundle: zoom)]
    let spans = CallSpanDetector.spans(
        moments: moments,
        transcripts: [speech(10, 300), speech(300, 640)]
    )

    #expect(spans == [CallSpan(platform: .zoom, start: at(0), end: at(640), speechSeconds: 630)])
    #expect(spans.first?.duration == 640)
}

@Test func speechBridgesTimeSpentInOtherApps() {
    let moments = [
        moment(0, to: 30, bundle: zoom),
        moment(30, to: 1_500, bundle: slack),
        moment(1_500, to: 1_560, bundle: zoom),
    ]
    let transcripts = stride(from: 0.0, to: 1_560, by: 240).map { speech($0, $0 + 200) }
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(spans.count == 1)
    #expect(spans.first?.start == at(0))
    #expect(spans.first?.end == at(1_640))
}

@Test func aLongSilentGapSplitsTwoCalls() {
    let moments = [moment(0, to: 600, bundle: zoom), moment(3_600, to: 4_200, bundle: zoom)]
    let transcripts = [speech(0, 600), speech(3_600, 4_200)]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(spans.map(\.start) == [at(0), at(3_600)])
    #expect(spans.map(\.end) == [at(600), at(4_200)])
}

@Test func anOpenCallAppWithoutSpeechIsNotACall() {
    let moments = [moment(0, to: 1_800, bundle: teams)]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: [speech(100, 120)])

    #expect(spans.isEmpty)
}

@Test func speechWithNoCallAppIsNotACall() {
    let moments = [moment(0, to: 1_800, bundle: chrome, url: "https://www.youtube.com/watch")]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: [speech(0, 1_800)])

    #expect(spans.isEmpty)
}

@Test func speechLongAfterTheCallDoesNotExtendIt() {
    let moments = [moment(0, to: 600, bundle: zoom)]
    let transcripts = [speech(0, 600), speech(1_200, 1_800)]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(spans.first?.end == at(600))
    #expect(spans.first?.speechSeconds == 600)
}

@Test func browserMeetingLinksAreCalls() {
    let links: [(String, CallPlatform)] = [
        ("https://meet.google.com/abc-defg-hij", .meet),
        ("https://us02web.zoom.us/j/123456789", .zoom),
        ("https://app.zoom.us/wc/123456789/join", .zoom),
        ("https://teams.microsoft.com/l/meetup-join/abc", .teams),
    ]
    for (link, platform) in links {
        let moments = [moment(0, to: 600, bundle: chrome, url: link)]
        let spans = CallSpanDetector.spans(moments: moments, transcripts: [speech(0, 600)])

        #expect(spans.map(\.platform) == [platform], "\(link)")
    }
}

@Test func otherPagesOnCallSitesAreNotCalls() {
    let links = [
        "https://meet.google.com/",
        "https://meet.google.com/landing",
        "https://zoom.us/pricing",
        "https://www.google.com/search?q=meet.google.com",
    ]
    for link in links {
        let moments = [moment(0, to: 600, bundle: chrome, url: link)]
        let spans = CallSpanDetector.spans(moments: moments, transcripts: [speech(0, 600)])

        #expect(spans.isEmpty, "\(link)")
    }
}

@Test func switchingPlatformStartsANewSpan() {
    let moments = [
        moment(0, to: 600, bundle: zoom),
        moment(600, to: 1_200, bundle: faceTime),
    ]
    let transcripts = [speech(0, 700), speech(700, 1_200)]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(
        spans == [
            CallSpan(platform: .zoom, start: at(0), end: at(600), speechSeconds: 700),
            CallSpan(platform: .faceTime, start: at(600), end: at(1_200), speechSeconds: 500),
        ]
    )
}

@Test func aCallThatEndsBeforeAnotherPlatformStartsIsTwoSpans() {
    let moments = [
        moment(0, to: 600, bundle: zoom),
        moment(720, to: 1_320, bundle: faceTime),
    ]
    let zoomTalk = stride(from: 0.0, to: 600, by: 60).map { speech($0, $0 + 50) }
    let faceTimeTalk = stride(from: 720.0, to: 1_320, by: 60).map { speech($0, $0 + 50) }
    let spans = CallSpanDetector.spans(moments: moments, transcripts: zoomTalk + faceTimeTalk)

    #expect(
        spans == [
            CallSpan(platform: .zoom, start: at(0), end: at(600), speechSeconds: 500),
            CallSpan(platform: .faceTime, start: at(720), end: at(1_320), speechSeconds: 500),
        ]
    )
}

@Test func glancingAtAnotherCallAppKeepsOneSpan() {
    let moments = [
        moment(0, to: 300, bundle: zoom),
        moment(300, to: 360, bundle: teams),
        moment(360, to: 900, bundle: zoom),
        moment(900, to: 960, bundle: teams),
        moment(960, to: 1_800, bundle: zoom),
    ]
    let transcripts = stride(from: 0.0, to: 1_800, by: 60).map { speech($0, $0 + 50) }
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(
        spans == [CallSpan(platform: .zoom, start: at(0), end: at(1_800), speechSeconds: 1_500)]
    )
}

@Test func speechAloneCannotStretchACallForever() {
    let moments = [moment(0, to: 600, bundle: zoom)]
    let transcripts = stride(from: 0.0, to: 7_200, by: 60).map { speech($0, $0 + 50) }
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(spans == [CallSpan(platform: .zoom, start: at(0), end: at(950), speechSeconds: 800)])
}

@Test func micSpeechCountsToo() {
    let moments = [moment(0, to: 300, bundle: faceTime)]
    let spans = CallSpanDetector.spans(
        moments: moments,
        transcripts: [speech(0, 60, stream: .mic)]
    )

    #expect(spans.map(\.platform) == [.faceTime])
}

@Test func unsortedAndBackwardInputIsHandled() {
    let moments = [
        moment(900, to: 100, bundle: zoom),
        moment(0, to: 600, bundle: zoom),
    ]
    let transcripts = [speech(500, 400), speech(0, 120)]
    let spans = CallSpanDetector.spans(moments: moments, transcripts: transcripts)

    #expect(spans == [CallSpan(platform: .zoom, start: at(0), end: at(900), speechSeconds: 120)])
}

@Test func noInputIsNoSpans() {
    #expect(CallSpanDetector.spans(moments: [], transcripts: []).isEmpty)
    #expect(CallSpanDetector.spans(moments: [], transcripts: [speech(0, 600)]).isEmpty)
}

@Test func theMinimumSpeechCanBeLowered() {
    let moments = [moment(0, to: 600, bundle: zoom)]
    let transcripts = [speech(10, 20)]
    let spans = CallSpanDetector.spans(
        moments: moments,
        transcripts: transcripts,
        minimumSpeech: 5
    )

    #expect(spans.count == 1)
    #expect(CallSpanDetector.spans(moments: moments, transcripts: transcripts).isEmpty)
}
