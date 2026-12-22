import CoreVideo
import Foundation
import RecallCore

public protocol FrameSource: AnyObject, Sendable {
    func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws

    func stop() async

    func leftOutNote() async -> String?

    func steadyCounts() async -> SteadyCounts?
}

extension FrameSource {
    public func leftOutNote() async -> String? { nil }

    public func steadyCounts() async -> SteadyCounts? { nil }
}

public enum FrameOrigin: String, Sendable {
    case stream, snapshot
}

struct ArrivalBlock: Equatable, Sendable {
    var isBlocked: @Sendable () -> Bool = { false }

    static func == (_: ArrivalBlock, _: ArrivalBlock) -> Bool { true }
}

public struct FrameSourceSettings: Equatable, Sendable {
    public var resolutionScale: Double
    public var maxFramesPerSecond: Double
    public var exclusions: ExclusionList
    public var ledger: FrameLedger
    public var trial: VisualTrial
    var arrival = ArrivalBlock()
    var missed: MissedPictures?

    public init(
        resolutionScale: Double,
        maxFramesPerSecond: Double,
        exclusions: ExclusionList,
        ledger: FrameLedger = FrameLedger(),
        trial: VisualTrial = .off
    ) {
        self.resolutionScale = resolutionScale
        self.maxFramesPerSecond = maxFramesPerSecond
        self.exclusions = exclusions
        self.ledger = ledger
        self.trial = trial
    }
}

public struct FilterInEffect: Equatable, Sendable {
    public var includedProcessIDs: Set<Int32>
    public var exceptedWindowIDs: Set<UInt32>
    var ownWindowIDs: Set<UInt32> = []
    var windowByWindow: Set<Int32> = []
    var streams: [FilterContents] = []
    private var marked: [Int32: String] = [:]

    public init(includedProcessIDs: Set<Int32>, exceptedWindowIDs: Set<UInt32>) {
        self.includedProcessIDs = includedProcessIDs
        self.exceptedWindowIDs = exceptedWindowIDs
    }

    init(_ plan: CaptureFilterPlan, streams: [FilterContents]? = nil) {
        self.init(
            includedProcessIDs: plan.includedProcessIDs,
            exceptedWindowIDs: plan.exceptedWindowIDs
        )
        ownWindowIDs = Set(plan.ownWindows.keys)
        windowByWindow = plan.windowByWindow
        self.streams = streams ?? []
        guard streams != nil else { return }
        marked = plan.bundleIDs.filter {
            windowByWindow.contains($0.key) && SoundMark.browsers.contains($0.value)
        }
    }

    func plainTitle(_ listed: String, of processID: Int32) -> String {
        marked[processID].flatMap { SoundMark.removed(from: listed, bundleID: $0) } ?? listed
    }

    public func hides(windowID: UInt32, processID: Int32) -> Bool {
        if ownWindowIDs.contains(windowID) { return false }
        guard streams.isEmpty else {
            return !streams.contains { $0.shows(windowID: windowID, processID: processID) }
        }
        return !includedProcessIDs.contains(processID) || exceptedWindowIDs.contains(windowID)
    }

    func mayLack(windowID: UInt32, processID: Int32) -> Bool {
        guard !streams.isEmpty else { return hides(windowID: windowID, processID: processID) }
        return !streams.allSatisfy { $0.shows(windowID: windowID, processID: processID) }
    }

    func passesOver(_ window: OnScreenWindow) -> Bool {
        windowByWindow.contains(window.processID)
            && hides(windowID: window.windowID, processID: window.processID)
    }
}

public struct ScreenFrame: @unchecked Sendable {
    public var pixelBuffer: CVPixelBuffer
    public var capturedAt: Date
    public var displayID: UInt32
    public var heldAt: ContinuousClock.Instant
    public var filter: FilterInEffect?
    public var origin: FrameOrigin
    public var visibility: CaptureVisibility = .eligible
    public var apps: VisibleApps?
    public var shareApps: VisibleApps?
    var arrivedFront: FrontWindowStamp?
    var front: FrameFront?
    var ownWindow: UUID?
    var sight = Sight.something
    var hasDrawnTime = true
    var drawnAt: ContinuousClock.Instant?
    public var fillTicket: FillTicket?

    public init(
        pixelBuffer: CVPixelBuffer,
        capturedAt: Date,
        displayID: UInt32,
        heldAt: ContinuousClock.Instant = .now,
        origin: FrameOrigin = .stream
    ) {
        self.pixelBuffer = pixelBuffer
        self.capturedAt = capturedAt
        self.displayID = displayID
        self.heldAt = heldAt
        self.origin = origin
    }

    public var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    public var height: Int { CVPixelBufferGetHeight(pixelBuffer) }

    var hasNothingToSee: Bool {
        switch sight {
        case .something: false
        case .unsure: PixelBuffers.isBlack(pixelBuffer)
        case .nothing: true
        }
    }
}

public enum FrameSourceError: Error, Equatable, CustomStringConvertible {
    case permissionMissing
    case noDisplays
    case notAnswering

    public var description: String {
        switch self {
        case .permissionMissing: "needs Screen Recording permission"
        case .noDisplays: "no displays found"
        case .notAnswering: "macOS stopped answering"
        }
    }
}
