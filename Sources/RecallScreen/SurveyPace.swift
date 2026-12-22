struct SurveyPace: Sendable {
    static let longestBackOff = 5

    private(set) var deniedSurveys = 0

    static func deniedGap(after surveys: Int) -> Duration {
        guard surveys > 0 else { return .zero }
        let doubled = ScreenCaptureFrameSource.refreshInterval * (1 << min(surveys, longestBackOff))
        return min(doubled, ScreenCaptureFrameSource.restingSurveyGap)
    }

    mutating func due(
        resting: Bool,
        heldFrames: Int,
        sinceLast: Duration,
        ticketDenied: Bool,
        waitsToOpen: Bool = false
    ) -> Bool {
        let usual =
            waitsToOpen
            || ScreenCaptureFrameSource.surveyDue(
                resting: resting,
                heldFrames: heldFrames,
                sinceLast: sinceLast
            )
        guard ticketDenied else {
            deniedSurveys = 0
            return usual
        }
        let due = usual || sinceLast >= Self.deniedGap(after: deniedSurveys)
        if due { deniedSurveys += 1 }
        return due
    }
}
