import AppKit
import Observation
import RecallCore
import RecallKit
import RecallProcessTestSupport
import Testing

@testable import RecallApp
@testable import RecallAudio
@testable import RecallStorage

@MainActor
private final class OpeningStage {
    let fixture: TimelineFixture
    let panel = SearchPanelController()
    let model: SearchPanelModel
    let window: SearchWindow
    let sounds = SilentSounds()
    var access = true
    var keyWindow = true

    init() throws {
        _ = NSApplication.shared
        let fixture = try TimelineFixture()
        self.fixture = fixture
        var state = MenuState()
        state.isDatabaseOpen = true
        panel.frontmost = { nil }
        panel.displays = { [] }
        panel.pointer = { .zero }
        panel.present = { _ in }
        panel.restore = { _ in }
        panel.show(search: fixture.panel.search, state: state) { _ in false }
        model = try #require(panel.model)
        window = try #require(panel.window)
        window.contentView = NSView()
        window.timelineKeyWindow = { [weak self] _ in self?.keyWindow == true }
        let row = try fixture.moment(0, updated: 4)
        model.accept(SearchResponse(items: [row], mode: .keyword), for: model.request)
        model.marks.toggle(at: 0)
    }

    func close() {
        #expect(!window.isVisible && sounds.events.isEmpty)
        panel.dismiss()
        fixture.clean()
    }

    func open() throws -> TimelineSession {
        let selected = model.marks.handoff(context: fixture.context) { [weak self] _ in
            self?.access == true
        }
        let handoff = try #require(selected)
        let player = TimelinePlayerModel(makeSound: sounds.make, gate: PreviewAudioGate())
        model.showTimeline(handoff.items, canAccess: handoff.canAccess, player: player)
        return try #require(model.timeline)
    }

    func event(
        _ code: UInt16 = 124,
        flags: NSEvent.ModifierFlags = [.numericPad, .function],
        repeated: Bool = false,
        age: TimeInterval = 0,
        type: NSEvent.EventType = .keyDown
    ) throws -> NSEvent {
        let event = try #require(
            NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime - age,
                windowNumber: window.windowNumber,
                context: nil,
                characters: code == 124 ? "\u{F703}" : "",
                charactersIgnoringModifiers: code == 124 ? "\u{F703}" : "",
                isARepeat: repeated,
                keyCode: code
            )
        )
        try #require(!window.isVisible && event.window === window)
        return event
    }

    func key(
        _ code: UInt16 = 124,
        flags: NSEvent.ModifierFlags = [.numericPad, .function],
        repeated: Bool = false,
        age: TimeInterval = 0,
        type: NSEvent.EventType = .keyDown
    ) throws {
        window.sendEvent(try event(code, flags: flags, repeated: repeated, age: age, type: type))
    }

    func load(_ session: TimelineSession) async {
        await session.player.load(
            items: session.items,
            context: fixture.context,
            canAccess: model.gate(session) { true }
        )
    }

    func delayedLoad(
        _ session: TimelineSession,
        during: (Task<Void, Never>) async throws -> Void
    ) async throws {
        let database = fixture.context.database
        let release = DispatchSemaphore(value: 0)
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            DispatchQueue(label: "test.timeline.open").async {
                var entered = false
                do {
                    try database.inTransaction {
                        entered = true
                        ready.resume()
                        if release.wait(timeout: .now() + .seconds(longestWait)) == .timedOut {
                            Issue.record("The delayed read did not resume")
                        }
                    }
                } catch {
                    if entered { Issue.record(error) } else { ready.resume(throwing: error) }
                }
            }
        }
        var started = false
        let gate = model.gate(session) { true }
        let task = Task {
            await session.player.load(items: session.items, context: fixture.context) {
                started = true
                return gate()
            }
        }
        do {
            defer { release.signal() }
            while !started {
                try Task.checkCancellation()
                await Task.yield()
            }
            try #require(session.player.loading && session.player.evidence == nil)
            try await during(task)
        } catch {
            await task.value
            throw error
        }
        await task.value
    }
}

@MainActor
private final class OpeningChanges {
    var offsets = 0
    var frames = 0

    func watchOffset(_ player: TimelinePlayerModel) {
        withObservationTracking {
            _ = player.offset
        } onChange: { [weak self, weak player] in
            MainActor.assumeIsolated {
                guard let self, let player else { return }
                self.offsets += 1
                self.watchOffset(player)
            }
        }
    }

    func watchFrame(_ player: TimelinePlayerModel) {
        withObservationTracking {
            _ = player.frame
        } onChange: { [weak self, weak player] in
            MainActor.assumeIsolated {
                guard let self, let player else { return }
                self.frames += 1
                self.watchFrame(player)
            }
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineStartsAtOneRequestedFrameBeforeOrDuringTheRead() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    try await stage.fixture.movie(0.25, first: 0xFFFF_0000, second: 0xFF00_00FF)
    for before in [true, false] {
        let session = try stage.open()
        let player = session.player
        if before { try stage.key() }
        let changes = OpeningChanges()
        var localLookups = 0
        player.beforeLocalLookup = { localLookups += 1 }
        try await stage.delayedLoad(session) { _ in
            changes.watchFrame(player)
            changes.watchOffset(player)
            if !before { try stage.key() }
            try stage.key(repeated: true)
            try stage.key()
            try stage.key(type: .keyUp)
            #expect(player.offset == 0 && player.frame == nil)
        }
        await player.settled()
        #expect(changes.offsets == 1 && changes.frames == 1)
        #expect(localLookups == 0)
        #expect(player.offset == 1 && !player.playing && player.sound == .muted)
        #expect(player.frame?.record.capturedAt == stage.fixture.start.addingTimeInterval(1))
        let color = try TimelineFixture.color(of: player.image)
        #expect(color.blueComponent > 0.8 && color.redComponent < 0.2)
        try stage.key(repeated: true)
        #expect(player.offset == 2)
        try stage.key(123)
        #expect(player.offset == 1)
        try stage.key(53)
        #expect(stage.model.timeline == nil && player.image == nil)
    }
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineRequiresOneFreshUnmodifiedForwardPress() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    for flags: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
        let session = try stage.open()
        try stage.key(flags: flags)
        await stage.load(session)
        #expect(session.player.offset == 0)
    }
    for key in [123, 125, 126, 115, 119, 49, 40, 46, 3, 51, 0, 24, 29] as [UInt16] {
        let session = try stage.open()
        try await stage.delayedLoad(session) { _ in
            try stage.key()
            try stage.key(key)
        }
        let player = session.player
        #expect(player.canShow && player.offset == 0 && !player.playing && player.sound == .muted)
        #expect(player.expanded == (key == 3))
    }
    let repeatOnly = try stage.open()
    try stage.key(repeated: true)
    await stage.load(repeatOnly)
    #expect(repeatOnly.player.offset == 0)
    let stale = try stage.open()
    try stage.key(age: 1)
    await stage.load(stale)
    #expect(stale.player.offset == 0)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineAcceptsANewTapAfterExpiryWithoutRenewingOldInput() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    for fresh in [false, true] {
        let session = try stage.open()
        try await stage.delayedLoad(session) { _ in
            let start = ContinuousClock.now
            try stage.key()
            try stage.key(type: .keyUp)
            try #require(session.player.opening?.shouldAdvance == true)
            try await Task.sleep(for: .milliseconds(125), tolerance: .milliseconds(1))
            let oldRight = try stage.event()
            let oldLeft = try stage.event(123)
            let oldUp = try stage.event(type: .keyUp)
            try stage.key(repeated: true)
            try stage.key()
            try stage.key(type: .keyUp)
            try await Task.sleep(
                until: start + .milliseconds(380),
                tolerance: .milliseconds(1),
                clock: .continuous
            )
            #expect(session.player.opening?.shouldAdvance == false)
            try stage.key(repeated: true)
            stage.window.sendEvent(oldRight)
            stage.window.sendEvent(oldUp)
            #expect(session.player.opening?.shouldAdvance == false)
            if fresh {
                try stage.key()
                try stage.key(type: .keyUp)
                await Task.yield()
                _ = stage.window.performKeyEquivalent(with: oldLeft)
                stage.window.sendEvent(oldLeft)
                stage.window.sendEvent(oldRight)
                stage.window.sendEvent(oldUp)
                #expect(session.player.opening?.shouldAdvance == true)
            }
        }
        #expect(session.player.canShow && session.player.offset == (fresh ? 1 : 0))
    }
    let held = try stage.open()
    try stage.key()
    try await Task.sleep(for: .milliseconds(380))
    try stage.key(repeated: true)
    try stage.key()
    try stage.key(type: .keyUp)
    await stage.load(held)
    #expect(held.player.offset == 0)
    let recovered = try stage.open()
    try stage.key(age: 1)
    try stage.key()
    try stage.key(type: .keyUp)
    await stage.load(recovered)
    #expect(recovered.player.offset == 1)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineDiscardsStepsWhenFocusOrSelectionChangesEvenBriefly() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    stage.panel.keepOpen.on = true
    let page = SettingsModel(
        dataDirectory: stage.fixture.context.dataDirectory,
        usage: { nil },
        handle: { _ in Issue.record("Unexpected settings action") }
    )
    let editor = NSTextView()
    stage.window.contentView?.addSubview(editor)
    let changes: [(TimelinePlayerModel) -> Void] = [
        { player in
            player.backControlFocused = true
            player.backControlFocused = false
        },
        { player in
            player.expandControlFocused = true
            player.expandControlFocused = false
        },
        { player in
            player.soundControlFocused = true
            player.soundControlFocused = false
        },
        { _ in
            stage.panel.windowDidResignKey(
                Notification(name: NSWindow.didResignKeyNotification, object: stage.window)
            )
        },
        { _ in
            #expect(stage.window.makeFirstResponder(editor))
            #expect(stage.window.makeFirstResponder(nil))
        },
        { _ in
            stage.model.marks.toggle(at: 0)
            stage.model.marks.toggle(at: 0)
        },
        { _ in
            guard let session = stage.model.timeline else { return }
            let revoked = stage.model.gate(session) { false }
            #expect(!revoked())
        },
        { _ in
            stage.model.showSettings(page, starting: false)
            stage.model.returnToSearch()
        },
    ]
    for change in changes {
        let session = try stage.open()
        try await stage.delayedLoad(session) { _ in
            try stage.key()
            try #require(session.player.opening?.shouldAdvance == true)
            change(session.player)
        }
        #expect(stage.model.visibleTimeline === session)
        #expect(session.player.canShow && session.player.offset == 0)
    }
    for focusedAtPress in [false, true] {
        let session = try stage.open()
        stage.keyWindow = focusedAtPress
        try stage.key()
        stage.keyWindow = !focusedAtPress
        await stage.load(session)
        #expect(session.player.offset == 0)
    }
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineNeverCarriesInputThroughBackReplayStopOrASecondLoad() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    let old = try stage.open()
    try await stage.delayedLoad(old) { _ in
        try stage.key()
        try stage.key(53)
        _ = try stage.open()
        try stage.key(repeated: true)
    }
    let current = try #require(stage.model.timeline)
    await stage.load(current)
    #expect(old.player.evidence == nil && old.player.offset == 0)
    #expect(current !== old && current.player.canShow && current.player.offset == 0)

    let stopped = try stage.open()
    try stage.key()
    stopped.player.stop()
    await stage.load(stopped)
    #expect(stopped.player.canShow && stopped.player.offset == 0)

    let replaced = try stage.open()
    var next: Task<Void, Never>?
    try await stage.delayedLoad(replaced) { _ in
        try stage.key()
        var started = false
        next = Task {
            await replaced.player.load(items: replaced.items, context: stage.fixture.context) {
                started = true
                return replaced.canAccess()
            }
        }
        try await waitUntil("the second read to begin") { started }
        #expect(replaced.player.opening == nil)
    }
    await next?.value
    #expect(replaced.player.canShow && replaced.player.offset == 0)

    let selected = try stage.open()
    try await stage.delayedLoad(selected) { _ in
        try stage.key()
        try stage.key(15, flags: [.command, .option])
    }
    let recent = try #require(stage.model.timeline)
    #expect(recent.isRecent && recent.player.isLive && recent.player.opening == nil)
    #expect(selected.player.evidence == nil && selected.player.offset == 0)
    try stage.key(15, flags: [.command, .option])
    #expect(stage.model.timeline == nil)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineDropsInputOnCancellationDenialAndReadFailure() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    for cancel in [true, false] {
        let session = try stage.open()
        try await stage.delayedLoad(session) { task in
            try stage.key()
            if cancel { task.cancel() } else { stage.access = false }
        }
        #expect(session.player.evidence == nil && session.player.opening == nil)
        stage.access = true
        await stage.load(session)
        #expect(session.player.canShow && session.player.offset == 0)
    }
    let failed = try stage.open()
    try stage.key()
    let storage = stage.fixture.context.database.database
    try storage.locked { _ = try storage.prepare("DROP TABLE moments").step() }
    await stage.load(failed)
    #expect(failed.player.notice != nil && failed.player.opening == nil)
    #expect(failed.player.evidence == nil && failed.player.offset == 0)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineRejectsEventsFromAnEarlierSelectionOrFocusInterval() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    stage.panel.keepOpen.on = true
    let other = try stage.fixture.moment(6, updated: 10)
    _ = try stage.open()
    let prior = try stage.event()
    try stage.key(53)
    stage.model.accept(SearchResponse(items: [other], mode: .keyword), for: stage.model.request)
    stage.model.marks.toggle(at: 0)
    let session = try stage.open()
    try #require(session.items == [other])
    try await stage.delayedLoad(session) { _ in
        try #require(ProcessInfo.processInfo.systemUptime - prior.timestamp < 0.35)
        stage.window.sendEvent(prior)
        #expect(session.player.opening?.shouldAdvance == false)
    }
    #expect(session.player.offset == 0)
    let editor = NSTextView()
    stage.window.contentView?.addSubview(editor)
    for viaWindow in [true, false] {
        let opened = try stage.open()
        try await stage.delayedLoad(opened) { _ in
            try stage.key()
            let old = try stage.event()
            if viaWindow {
                stage.panel.windowDidResignKey(
                    Notification(name: NSWindow.didResignKeyNotification, object: stage.window)
                )
                stage.panel.windowDidBecomeKey(
                    Notification(name: NSWindow.didBecomeKeyNotification, object: stage.window)
                )
            } else {
                try #require(stage.window.makeFirstResponder(editor))
                try #require(stage.window.makeFirstResponder(nil))
            }
            stage.window.sendEvent(old)
            #expect(opened.player.opening?.shouldAdvance == false)
            try stage.key()
            try stage.key(type: .keyUp)
        }
        #expect(opened.player.offset == 1)
    }
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineDoesNotDelayPlaybackOrSoundCommandsOrBypassConsent() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    let tape = try stage.fixture.recording(5, seconds: 4)
    let line = try stage.fixture.speech(5, length: 3, segment: tape)
    stage.model.accept(SearchResponse(items: [line], mode: .keyword), for: stage.model.request)
    stage.model.marks.toggle(at: 0)
    let session = try stage.open()
    try await stage.delayedLoad(session) { _ in
        try stage.key()
        try stage.key(46)
        try stage.key(49)
        try stage.key(40)
    }
    let player = session.player
    #expect(player.hasSpeech && !player.playing && player.sound == .muted && player.offset == 0)
    try stage.key(46)
    try #require(player.sound == .asking)
    try stage.key()
    #expect(player.offset == 0 && player.sound == .asking)
    try stage.key(53)
    #expect(stage.model.timeline === session && player.sound == .muted)
    try stage.key(53)
    #expect(stage.model.timeline == nil)
}

@MainActor @Test(.timeLimit(.minutes(10)))
func openingTimelineLeavesOtherShortcutsAndPointerInputWithTheirControls() async throws {
    let stage = try OpeningStage()
    defer { stage.close() }
    var settings = 0
    stage.panel.openSettings = { settings += 1 }
    let session = try stage.open()
    try await stage.delayedLoad(session) { _ in
        try stage.key()
        let command = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: stage.window.windowNumber,
                context: nil,
                characters: ",",
                charactersIgnoringModifiers: ",",
                isARepeat: false,
                keyCode: 43
            )
        )
        #expect(stage.window.performKeyEquivalent(with: command))
        #expect(settings == 1 && session.player.opening?.shouldAdvance == false)
        try stage.key()
        try #require(session.player.opening?.shouldAdvance == true)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let pointer = try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: 25, y: 25),
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: stage.window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 0
                )
            )
            stage.window.sendEvent(pointer)
        }
    }
    #expect(session.player.canShow && session.player.offset == 0)
    try stage.key(13, flags: .command)
    #expect(stage.panel.model == nil && session.player.evidence == nil)
}
