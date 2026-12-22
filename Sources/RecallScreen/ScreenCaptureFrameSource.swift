import AppKit
import CoreGraphics
import OSLog
import RecallCore
import ScreenCaptureKit

protocol CapturedDisplay: AnyObject, Sendable {
    var displayID: UInt32 { get }
    func start() async throws
    func retire()
    func stop() async
    func rest(_ resting: Bool) async
    func update(_ filter: SCContentFilter) async -> Bool
    func takeTicketDenial() -> Bool
    func steadyCounts() -> SteadyCounts?
    func picture(ownWindow: Bool)
    func picture(
        showing filter: SCContentFilter,
        requestedAt: Date,
        ticket: FillTicket
    ) -> Bool
}

extension CapturedDisplay {
    func picture(ownWindow: Bool) {}
    func picture(
        showing filter: SCContentFilter,
        requestedAt: Date,
        ticket: FillTicket
    ) -> Bool { false }
}

private final class DisplayReference: @unchecked Sendable {
    weak var display: (any CapturedDisplay)?

    init(_ display: any CapturedDisplay) {
        self.display = display
    }
}

public actor ScreenCaptureFrameSource: FrameSource {
    public static let refreshInterval: Duration = .seconds(2)
    public static let restingSurveyGap: Duration = .seconds(60)
    static let displaysChanged = "the displays changed"
    static let filterWayChanged = "changing how browser windows are left out"

    static func isPlanned(_ reason: String) -> Bool {
        reason == displaysChanged || reason == filterWayChanged
    }

    private var streams: [any CapturedDisplay] = []
    private var opening: UUID?
    private var shutdown: Task<Void, Never>?
    private var exclusions = ExclusionList.defaults
    private var unreadAddress = UnreadAddressPolicy.leaveOut
    private var recordingEvidence = false
    var way = FilterWay()
    private var arrival = ArrivalBlock()
    private var refreshTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let addresses = BrowserWindowAddresses()
    private var records = WindowRecords()
    private var refresher: CoalescingRefresh?
    private(set) var newWindows: NewWindowPictures?
    private var changedDuringCheck = false
    private(set) var flow: FrameFlow? {
        didSet { surveyFailed = false }
    }
    private var surveyFailed = false
    private var receivedAtLastSurvey = 0
    private var streamsResting = false
    private(set) var lastSurveyAt = ContinuousClock.now
    private var surveyPace = SurveyPace()
    private var deliver: (@Sendable (ScreenFrame) -> Void)?
    private var reportStop: (@Sendable (String) -> Void)?
    private let deadline: CaptureDeadline
    private var session: UUID?
    private var isInterrupted = false
    private var quickStarts = 0
    private let detection: BrowserDetection
    private let system: CaptureSystem
    private var windowEvents: BrowserWindowEvents?

    public init(detection: BrowserDetection = .shared) {
        self.init(detection: detection, deadline: CaptureDeadline())
    }

    init(
        detection: BrowserDetection = .shared,
        deadline: CaptureDeadline,
        system: CaptureSystem = CaptureSystem()
    ) {
        self.detection = detection
        self.deadline = deadline
        self.system = system
    }

    public func leftOutNote() async -> String? {
        guard let flow else { return nil }
        let filter = await flow.filterNote
        let exclusions = await flow.plan?.leftOutNote
        guard self.flow === flow else { return nil }
        let warning = surveyFailed ? "window survey failed, exclusions may be out of date" : nil
        let notes = [warning, filter, exclusions].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }

    public func steadyCounts() async -> SteadyCounts? {
        let reports = streams.compactMap { $0.steadyCounts() }
        guard !reports.isEmpty else { return nil }
        return reports.reduce(into: SteadyCounts()) { $0.add($1) }
    }

    public func start(
        settings: FrameSourceSettings,
        onFrame: @escaping @Sendable (ScreenFrame) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        guard system.isAllowed() else {
            throw FrameSourceError.permissionMissing
        }
        guard opening == nil, shutdown == nil, flow == nil, streams.isEmpty else {
            throw CancellationError()
        }
        let token = UUID()
        opening = token
        defer { if opening == token { opening = nil } }
        exclusions = settings.exclusions
        unreadAddress = settings.trial.unreadAddress
        recordingEvidence = settings.trial.recordsEvidence
        way.wants(
            settings.trial.checkedBrowserWindows && !recordingEvidence
                && system.canNameWindows
        )
        let startedAt = ContinuousClock.now
        settings.ledger.countSurvey { $0.enumerations += 1 }
        let screen: StartingScreen
        do {
            let survey = captureSurvey(starting: true)
            screen = try await deadline.run(within: startLimit) { [system] in
                try await system.look(survey)
            }
        } catch {
            if opening == token {
                startFailed(error)
                records = WindowRecords()
            }
            throw error
        }
        let plan = screen.plan
        try Task.checkCancellation()
        guard opening == token else { throw CancellationError() }
        guard !screen.displays.isEmpty else { throw FrameSourceError.noDisplays }
        way.started(with: plan, at: startedAt)
        let childWindows = way.childWindows
        let stopped: @Sendable (String) -> Void = { reason in
            Task {
                if !Self.isPlanned(reason) { await self.interrupted(token) }
                onStop(reason)
            }
        }
        deliver = onFrame
        reportStop = stopped
        session = token
        let flow = FrameFlow(
            maxFramesPerSecond: settings.maxFramesPerSecond,
            displays: screen.displays.count,
            exclusions: exclusions,
            ledger: settings.ledger,
            listWindows: system.listWindows,
            missed: settings.missed
        )
        settings.ledger.surveyTook(ContinuousClock.now - startedAt)
        await beginFlow(
            flow,
            plan: plan,
            displays: screen.displays.map(\.displayID),
            startedAt: startedAt,
            arrival: settings.arrival
        )
        Self.log(plan)
        do {
            for display in screen.displays {
                try Task.checkCancellation()
                guard opening == token else { throw CancellationError() }
                settings.ledger.countSurvey { $0.startupFilters += 1 }
                let displayFrame = display.frame
                let request = StreamRequest(
                    settings: settings,
                    childWindows: childWindows,
                    fillTicket: { flow.fillTicket(onDisplay: $0, at: displayFrame) },
                    onFrame: gated(
                        flow: flow,
                        displayFrame: displayFrame,
                        arrival: settings.arrival
                    ),
                    onStop: stopped
                )
                let stream = try display.makeStream(request)
                try await startDisplay(stream)
            }
            guard opening == token else { throw CancellationError() }
            quickStarts = 0
            if system.followsChanges { watchForChanges(flow: flow, onStop: stopped) }
        } catch {
            if opening == token { await stop() }
            throw error
        }
    }

    func startDisplay(_ display: any CapturedDisplay) async throws {
        guard shutdown == nil else {
            display.retire()
            await display.stop()
            throw CancellationError()
        }
        streams.append(display)
        do {
            try await deadline.run(within: startLimit) { try await display.start() }
            try Task.checkCancellation()
            guard streams.contains(where: { $0 === display }) else { throw CancellationError() }
        } catch {
            if streams.contains(where: { $0 === display }) {
                startFailed(error)
                await stop()
            }
            throw error
        }
    }

    func beginFlow(
        _ flow: FrameFlow,
        plan: CaptureFilterPlan,
        displays: [UInt32],
        startedAt: ContinuousClock.Instant = .now,
        arrival: ArrivalBlock = ArrivalBlock()
    ) async {
        self.flow = flow
        self.arrival = arrival
        lastSurveyAt = startedAt
        await flow.started(plan: plan, displays: displays)
    }

    public func stop() async {
        if let shutdown {
            await shutdown.value
            return
        }
        opening = nil
        let closing = streams
        streams = []
        let previous = flow
        flow = nil
        deliver = nil
        reportStop = nil
        for stream in closing { stream.retire() }
        if previous != nil { OwnWindows.shared.onChange(nil) }
        refreshTask?.cancel()
        refreshTask = nil
        retryTask?.cancel()
        retryTask = nil
        refresher = nil
        newWindows = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        streamsResting = false
        surveyPace = SurveyPace()
        windowEvents?.stop()
        windowEvents = nil
        records = WindowRecords()
        let stopLimit = isInterrupted ? deadline.stopAfterInterruption : deadline.stop
        isInterrupted = false
        session = nil
        let task = Task {
            await previous?.stopped()
            await withTaskGroup(of: Void.self) { group in
                for stream in closing {
                    group.addTask { await self.close(stream, within: stopLimit) }
                }
            }
            shutdown = nil
        }
        shutdown = task
        await task.value
    }

    private var startLimit: Duration {
        let limits = deadline.startsAfterInterruption
        guard quickStarts > 0, quickStarts <= limits.count else { return deadline.start }
        return limits[limits.count - quickStarts]
    }

    private func startFailed(_ error: any Error) {
        guard error as? FrameSourceError == .notAnswering else { return }
        isInterrupted = !streams.isEmpty
        quickStarts = max(0, quickStarts - 1)
    }

    func interrupted(_ stopped: UUID?) {
        guard stopped == session else { return }
        isInterrupted = true
        quickStarts = deadline.startsAfterInterruption.count
    }

    private nonisolated func close(
        _ stream: any CapturedDisplay,
        within limit: Duration
    ) async {
        let answer: Void? = try? await deadline.run(within: limit) { await stream.stop() }
        if answer == nil {
            Logger(subsystem: "io.github.harsha0912.recall", category: "visual").error(
                "gave up on stopping a display stream that macOS did not answer"
            )
        }
    }

    func reportStops(to handler: @escaping @Sendable (String) -> Void) {
        reportStop = handler
    }

    private func stoppedAnswering(_ flow: FrameFlow) {
        guard self.flow === flow, let report = reportStop else { return }
        reportStop = nil
        report(FrameSourceError.notAnswering.description)
    }

    private func refresh(for flow: FrameFlow) async {
        guard self.flow === flow else { return }
        changedDuringCheck = true
        if let newWindows { Task { await newWindows.windowsChanged() } }
        await refresher?.request()
    }

    func periodicRefresh(for flow: FrameFlow, resting: Bool) async {
        guard self.flow === flow, !Task.isCancelled else { return }
        await restStreams(resting)
        guard self.flow === flow, !Task.isCancelled else { return }
        flow.gate.lookForOwnWindow()
        let denied = streams.map { $0.takeTicketDenial() }.contains(true)
        let due = surveyPace.due(
            resting: resting,
            heldFrames: flow.held.count,
            sinceLast: ContinuousClock.now - lastSurveyAt,
            ticketDenied: denied,
            waitsToOpen: flow.gate.waitsToOpenByWindow
        )
        if due { await refresh(for: flow) }
        guard self.flow === flow, !Task.isCancelled else { return }
        guard !arrival.isBlocked() else { return }
        for stream in streams
        where flow.gate.owesPicture(on: stream.displayID)
            || flow.takeMissedPicture(on: stream.displayID)
        {
            stream.picture(ownWindow: false)
        }
    }

    static func surveyDue(resting: Bool, heldFrames: Int, sinceLast: Duration) -> Bool {
        !resting || heldFrames > 0 || sinceLast >= restingSurveyGap
    }

    private func restStreams(_ resting: Bool) async {
        guard !Task.isCancelled, flow != nil, resting != streamsResting else { return }
        streamsResting = resting
        let current = flow
        let late = current.map { flow in
            deadline.watch(within: deadline.refresh) { [weak self] in
                await self?.stoppedAnswering(flow)
            }
        }
        defer { late?.cancel() }
        for reference in streams.map(DisplayReference.init) {
            guard flow === current, !Task.isCancelled else { return }
            await reference.display?.rest(resting)
        }
    }

    func gated(
        flow: FrameFlow,
        displayFrame: CGRect,
        arrival: ArrivalBlock
    ) -> @Sendable (ScreenFrame) -> Void {
        { [weak self] frame in
            guard !arrival.isBlocked() else {
                flow.ledger.received()
                flow.ledger.dropped(.away)
                return
            }
            if flow.arrived(frame, onDisplayAt: displayFrame) {
                Task { await self?.refresh(for: flow) }
            }
        }
    }

    private func survey(
        watch: SurveyWatch? = nil
    ) async throws -> (SCShareableContent, CaptureFilterPlan) {
        try await captureSurvey().take { watch?.phase($0) }
    }

    func captureSurvey(starting: Bool = false) -> CaptureSurvey {
        CaptureSurvey(
            exclusions: exclusions,
            unreadAddress: unreadAddress,
            recordingEvidence: recordingEvidence,
            checkedBrowserWindows: starting ? way.isWanted : way.namesWindows,
            detection: detection,
            addresses: addresses,
            records: records
        )
    }

    func repeatSurvey<Snapshot>(
        for flow: FrameFlow,
        take: @Sendable (isolated ScreenCaptureFrameSource) async throws -> Snapshot
    ) async -> Snapshot? {
        do {
            flow.ledger.countSurvey { $0.enumerations += 1 }
            let snapshot = try await take(self)
            guard self.flow === flow else { return nil }
            if !Task.isCancelled { surveyFailed = false }
            return snapshot
        } catch {
            if self.flow === flow, !Task.isCancelled, !(error is CancellationError) {
                surveyFailed = true
            }
            return nil
        }
    }

    typealias Survey =
        @Sendable (isolated ScreenCaptureFrameSource, SurveyWatch) async throws ->
        (SCShareableContent, CaptureFilterPlan)

    func makeRefresher(for flow: FrameFlow, survey: @escaping Survey) -> CoalescingRefresh {
        CoalescingRefresh { [weak self] in
            await self?.refreshOnce(for: flow, survey: survey)
        }
    }

    private func refreshOnce(for flow: FrameFlow, survey: @escaping Survey) async {
        guard !Task.isCancelled, !streams.isEmpty, self.flow === flow, await flow.maySurvey,
            self.flow === flow, !Task.isCancelled
        else { return }
        changedDuringCheck = false
        let startedAt = ContinuousClock.now
        lastSurveyAt = startedAt
        let watch = flow.ledger.surveys
        let received = flow.ledger.snapshot.received
        watch.begin(afterWaiting: !streamsResting && received - receivedAtLastSurvey >= 2)
        receivedAtLastSurvey = received
        defer { watch.finish() }
        let late = deadline.watch(within: deadline.refresh) { [weak self] in
            await self?.stoppedAnswering(flow)
        }
        defer { late.cancel() }
        let surveyResult = await repeatSurvey(for: flow) { source in
            try await survey(source, watch)
        }
        guard let (content, plan) = surveyResult, !streams.isEmpty, self.flow === flow else {
            return
        }
        watch.phase("filter update")
        await use(
            found(content, plan: plan, startedAt: startedAt),
            for: flow,
            late: late
        ) { source in
            let startedAt = ContinuousClock.now
            let unwatched = SurveyWatch(name: "new window", write: { _ in })
            let again = await source.repeatSurvey(for: flow) { try await survey($0, unwatched) }
            return again.map { source.found($0.0, plan: $0.1, startedAt: startedAt) }
        }
    }

    private func found(
        _ content: SCShareableContent,
        plan: CaptureFilterPlan,
        startedAt: ContinuousClock.Instant
    ) -> FoundScreen {
        nonisolated(unsafe) let snapshot = content
        return FoundScreen(
            plan: plan,
            startedAt: startedAt,
            listed: content.windowOwners(),
            makeFilter: { id in
                guard let display = snapshot.displays.first(where: { $0.displayID == id }) else {
                    return nil
                }
                return snapshot.filter(for: display, plan: plan)
            }
        )
    }

    func use(
        _ found: FoundScreen,
        for flow: FrameFlow,
        late: Task<Void, Never>? = nil,
        lookAgain:
            @escaping @Sendable (isolated ScreenCaptureFrameSource) async -> FoundScreen? = { _ in
                nil
            }
    ) async {
        let found = found.fitting(childWindows: way.childWindows)
        let plan = found.plan
        let targets = streams.map(DisplayReference.init)
        let displays = streams.map(\.displayID)
        let early = await newWindowPictures(
            of: found,
            for: flow,
            on: targets,
            displays: displays,
            lookAgain: lookAgain
        )
        guard self.flow === flow else { return }
        newWindows = early
        let result = await Self.updateFilters(
            flow: flow,
            startedAt: found.startedAt,
            plan: plan,
            displays: displays,
            listed: found.listed,
            makeFilter: found.makeFilter,
            update: { id, filter in
                guard !Task.isCancelled,
                    let stream = targets.first(where: { $0.display?.displayID == id })?.display
                else {
                    return false
                }
                await early?.begin()
                let succeeded = await stream.update(filter)
                await early?.finished(id)
                return succeeded
            }
        )
        if let early {
            late?.cancel()
            let ending = deadline.watch(within: deadline.refresh) { [weak self] in
                await self?.stoppedAnswering(flow)
            }
            let tookPicture = await early.end()
            ending.cancel()
            if newWindows === early { newWindows = nil }
            if tookPicture, self.flow === flow { await refresher?.request() }
        }
        guard self.flow === flow else { return }
        if result.filterChanged {
            Self.log(plan)
        }
        if let delay = result.retryIn {
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.refresh(for: flow)
            }
        }
        for frame in result.released {
            deliver?(frame)
        }
        if flow.gate.ownWindowNeedsPicture {
            for stream in streams { stream.picture(ownWindow: true) }
        }
        startOver(after: plan, owners: found.listed, at: found.startedAt)
    }

    func startOver(
        after plan: CaptureFilterPlan,
        owners: [UInt32: Int32],
        at time: ContinuousClock.Instant
    ) {
        guard way.startsOver(after: plan, owners: owners, at: time), let report = reportStop
        else { return }
        reportStop = nil
        report(Self.filterWayChanged)
    }

    private func lookAgain(
        with look: @Sendable (isolated ScreenCaptureFrameSource) async -> FoundScreen?
    ) async -> FoundScreen? {
        await look(self)?.fitting(childWindows: way.childWindows)
    }

    private func newWindowPictures(
        of found: FoundScreen,
        for flow: FrameFlow,
        on targets: [DisplayReference],
        displays: [UInt32],
        lookAgain:
            @escaping @Sendable (isolated ScreenCaptureFrameSource) async -> FoundScreen?
    ) async -> NewWindowPictures? {
        guard found.plan.isWindowByWindow else { return nil }
        let shown = await flow.shownPlans
        let arrival = arrival
        let early = NewWindowPictures(
            flow: flow,
            found: found,
            shown: shown,
            displays: displays,
            isAway: { arrival.isBlocked() },
            lookAgain: { [weak self] in
                guard let self else { return nil }
                return await self.lookAgain(with: lookAgain)
            },
            hidesSomething: { [weak self] in
                Task { await self?.refresh(for: flow) }
            },
            ask: { id, filter, requestedAt, ticket in
                targets.first { $0.display?.displayID == id }?.display?
                    .picture(showing: filter, requestedAt: requestedAt, ticket: ticket) ?? false
            },
            sleep: deadline.sleep
        )
        if changedDuringCheck { await early?.windowsChanged() }
        return early
    }

    static func updateFilters(
        flow: FrameFlow,
        startedAt: ContinuousClock.Instant,
        plan: CaptureFilterPlan,
        displays: [UInt32],
        listed: [UInt32: Int32],
        makeFilter: @Sendable (UInt32) -> SCContentFilter?,
        update: @Sendable (UInt32, SCContentFilter) async -> Bool
    ) async -> FrameFlow.Surveyed {
        flow.ledger.countSurvey { $0.displayChecks += displays.count }
        return await flow.surveyed(
            startedAt: startedAt,
            plan: plan,
            displays: displays,
            listed: listed
        ) { id in
            guard let filter = makeFilter(id) else { return false }
            flow.ledger.countSurvey {
                $0.filtersBuilt += 1
                $0.updatesAttempted += 1
            }
            let succeeded = await update(id, filter)
            if succeeded { flow.ledger.countSurvey { $0.updatesSucceeded += 1 } }
            return succeeded
        }
    }

    private static func log(_ plan: CaptureFilterPlan) {
        let leftOut = plan.exceptedWindowIDs.count
        Logger(subsystem: "io.github.harsha0912.recall", category: "visual").log(
            """
            visual filter: \(plan.streamProcessIDs.count) apps, \(leftOut) windows \
            left out, \(plan.clearedBrowserWindows.count) browser windows cleared
            """
        )
    }

    static func displaysMoved(_ flow: FrameFlow, onStop: @Sendable (String) -> Void) {
        flow.wanted.end()
        onStop(displaysChanged)
    }

    func refreshes(with refresher: CoalescingRefresh) { self.refresher = refresher }

    private func watchForChanges(flow: FrameFlow, onStop: @escaping @Sendable (String) -> Void) {
        refreshes(
            with: makeRefresher(for: flow) { source, watch in
                try await source.survey(watch: watch)
            }
        )
        let host = LiveBrowserWatchHost(detection: detection, exclusions: exclusions)
        let events = BrowserWindowEvents(host: host)
        windowEvents = events
        events.start(onWindowOf: { [weak self] processID in
            flow.windowAppeared(at: ContinuousClock.now, of: processID)
            Task { await self?.refresh(for: flow) }
        })
        OwnWindows.shared.onChange { [weak self] in
            Task { await self?.refresh(for: flow) }
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: nil
            ) { _ in Self.displaysMoved(flow, onStop: onStop) }
        )
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    Task { await self?.refresh(for: flow) }
                }
            )
        }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.refreshInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self?.periodicRefresh(for: flow, resting: UserInput.isResting())
            }
        }
    }
}
