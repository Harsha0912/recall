import CoreGraphics
import RecallCore
import ScreenCaptureKit

struct SurveyedDisplay: Equatable, Sendable {
    let id: UInt32
    let frame: CGRect
}

protocol SurveyedScreen: Sendable {
    var plan: CaptureFilterPlan { get }
    var displays: [SurveyedDisplay] { get }

    func filter(for displayID: UInt32) -> SCContentFilter?

    func stream(
        for displayID: UInt32,
        settings: FrameSourceSettings,
        fillTicket: @escaping @Sendable (UInt32) -> FillTicket?,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws -> any CapturedDisplay
}

struct CaptureSystem: Sendable {
    var isAllowed: @Sendable () -> Bool
    var survey:
        @Sendable (CaptureSurvey, @escaping @Sendable (String) -> Void) async throws ->
            any SurveyedScreen
    var listWindows: @Sendable () -> [OnScreenWindow]
    var watchHost: @Sendable (BrowserDetection, ExclusionList) -> any BrowserWatchHost

    static let live = CaptureSystem(
        isAllowed: { CGPreflightScreenCaptureAccess() },
        survey: { survey, phase in
            let (content, plan) = try await survey.take(phase: phase)
            return SystemScreen(content: content, plan: plan)
        },
        listWindows: OnScreenWindow.all,
        watchHost: { LiveBrowserWatchHost(detection: $0, exclusions: $1) }
    )
}

private struct SystemScreen: SurveyedScreen, @unchecked Sendable {
    let content: SCShareableContent
    let plan: CaptureFilterPlan

    var displays: [SurveyedDisplay] {
        content.displays.map { SurveyedDisplay(id: $0.displayID, frame: $0.frame) }
    }

    func filter(for displayID: UInt32) -> SCContentFilter? {
        display(displayID).map { content.filter(for: $0, plan: plan) }
    }

    func stream(
        for displayID: UInt32,
        settings: FrameSourceSettings,
        fillTicket: @escaping @Sendable (UInt32) -> FillTicket?,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws -> any CapturedDisplay {
        guard let display = display(displayID) else { throw FrameSourceError.noDisplays }
        return try DisplayStream(
            display: display,
            filter: content.filter(for: display, plan: plan),
            settings: settings,
            fillTicket: fillTicket,
            onFrame: onFrame,
            onStop: onStop
        )
    }

    private func display(_ id: UInt32) -> SCDisplay? {
        content.displays.first { $0.displayID == id }
    }
}
