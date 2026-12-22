import CoreGraphics
import Foundation
import RecallCore
import ScreenCaptureKit

struct StreamRequest: Sendable {
    var settings: FrameSourceSettings
    var childWindows: Bool
    var fillTicket: @Sendable (UInt32) -> FillTicket?
    var onFrame: @Sendable (ScreenFrame) -> Void
    var onStop: @Sendable (String) -> Void
}

struct StartingDisplay: Sendable {
    var displayID: UInt32
    var frame: CGRect
    var makeStream: @Sendable (StreamRequest) throws -> any CapturedDisplay
}

struct StartingScreen: Sendable {
    var plan: CaptureFilterPlan
    var displays: [StartingDisplay]
}

struct FoundScreen: Sendable {
    let plan: CaptureFilterPlan
    let startedAt: ContinuousClock.Instant
    let listed: [UInt32: Int32]
    let makeFilter: @Sendable (UInt32) -> SCContentFilter?

    func fitting(childWindows: Bool) -> FoundScreen {
        guard !plan.fits(childWindows: childWindows) else { return self }
        return FoundScreen(plan: plan, startedAt: startedAt, listed: listed) { _ in nil }
    }
}

struct CaptureSystem: Sendable {
    var isAllowed: @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() }
    var canNameWindows = CaptureFilterPlan.canNameWindows
    var look: @Sendable (CaptureSurvey) async throws -> StartingScreen = Self.lookAtScreen
    var listWindows: @Sendable () -> [OnScreenWindow] = OnScreenWindow.all
    var followsChanges = true

    @Sendable static func lookAtScreen(with survey: CaptureSurvey) async throws -> StartingScreen {
        let (content, plan) = try await survey.take()
        nonisolated(unsafe) let snapshot = content
        let displays = content.displays.map { display in
            nonisolated(unsafe) let display = display
            return StartingDisplay(displayID: display.displayID, frame: display.frame) { request in
                try DisplayStream(
                    display: display,
                    filter: snapshot.filter(for: display, plan: plan),
                    settings: request.settings,
                    childWindows: request.childWindows,
                    fillTicket: request.fillTicket,
                    onFrame: request.onFrame,
                    onStop: request.onStop
                )
            }
        }
        return StartingScreen(plan: plan, displays: displays)
    }
}
