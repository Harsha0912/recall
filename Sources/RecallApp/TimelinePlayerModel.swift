import AppKit
import Observation
import RecallKit
import RecallStorage

@MainActor @Observable
final class TimelinePlayerModel {
    typealias MakeSound = @MainActor (Data) throws -> any TimelineSound
    typealias Tick = @MainActor () async throws -> TimeInterval

    enum Sound: Equatable {
        case muted
        case asking
        case on
    }

    enum Stage: Equatable {
        case shown
        case loading
        case failed
        case saving
        case missing
        case speechOnly
    }

    private(set) var evidence: TimelineEvidence?
    private(set) var loading = true
    private(set) var message: String?
    private(set) var offset: TimeInterval = 0
    private(set) var playing = false
    private(set) var preparing = false
    private(set) var frame: TimelineFrame?
    private(set) var image: NSImage?
    private(set) var frameLoading = false
    private(set) var frameMessage: String?
    private(set) var silent: Set<TimelineSource> = []
    private(set) var sound = Sound.muted
    var expanded = false

    private let makeSound: MakeSound
    private let tick: Tick
    private let refreshDelay: Duration
    private let watchWindow: (hold: Duration, settle: Duration)
    private let now: @MainActor () -> Date
    private var items: [SearchItem] = []
    private var context: CaptureContext?
    private var offloaded: OffloadedMedia?
    private var canAccess: @MainActor () -> Bool = { false }
    private var loadID = UUID()
    private var imageID = UUID()
    private var reader = MomentMovieReader()
    private var frameTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var probes: [Int: Int] = [:]
    private var reloading = false
    private var sounds: (stretch: Int, ready: [TimelineSource: any TimelineSound])?
    private var sounding: Set<TimelineSource> = []
    private var soundID = UUID()

    init(
        makeSound: @escaping MakeSound = { try RecordedSound(clip: $0) },
        tick: @escaping Tick = {
            let clock = ContinuousClock()
            let start = clock.now
            try await Task.sleep(for: .milliseconds(50))
            let passed = (clock.now - start).components
            return TimeInterval(passed.seconds) + TimeInterval(passed.attoseconds) / 1e18
        },
        refreshDelay: Duration = .milliseconds(500),
        watchWindow: (hold: Duration, settle: Duration) = (.seconds(2), .seconds(10)),
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.makeSound = makeSound
        self.tick = tick
        self.refreshDelay = refreshDelay
        self.watchWindow = watchWindow
        self.now = now
    }

    var canShow: Bool { evidence != nil && message == nil && canAccess() }

    var audible: Bool { !sounding.isEmpty }

    var hasSpeech: Bool { evidence?.speech.isEmpty == false }

    var notice: String? {
        guard !loading else { return nil }
        if let message { return message }
        return canShow ? nil : "This timeline is no longer available."
    }

    var place: TimelinePlace? { evidence?.selection.place(at: offset) }

    var currentLine: TimelineSource? {
        guard let evidence, let place else { return nil }
        return evidence.line(at: place)
    }

    var frameStage: Stage {
        if image != nil, frame != nil { return .shown }
        if frameLoading { return .loading }
        if frameMessage != nil { return .failed }
        guard let evidence, let place, evidence.showsScreen(in: place.stretch) else {
            return .speechOnly
        }
        return evidence.saving.contains(place.stretch) ? .saving : .missing
    }

    var canCheckAgain: Bool { frameStage == .missing }

    var frameAccessibilityLabel: String? {
        guard canShow, image != nil, let frame else { return nil }
        let time = frame.record.capturedAt.formatted(date: .abbreviated, time: .standard)
        return "Screen frame saved at \(time)"
    }

    func load(
        items: [SearchItem],
        context: CaptureContext,
        offloaded: OffloadedMedia? = nil,
        canAccess: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard !Task.isCancelled, canAccess() else { return }
        stop()
        self.canAccess = canAccess
        self.items = items
        self.context = context
        self.offloaded = offloaded
        let token = UUID()
        loadID = token
        defer {
            if token == loadID, Task.isCancelled || !canAccess() { stop() }
        }
        loading = true
        message = nil
        do {
            var loaded = try await TimelineEvidence.load(items: items, context: context)
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            loaded.saving = TimelineEvidence.recent(loaded.selection, now: now())
            evidence = loaded
            silent = Set(
                loaded.selection.periods.map(\.source).filter {
                    if case .speech = $0 { loaded.speech[$0] == nil } else { false }
                }
            )
            loading = false
            showFrame()
            watchForFrames(token: token)
        } catch {
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            fail()
        }
    }

    func seek(to value: TimeInterval) {
        guard allowed(), let evidence else { return }
        offset = min(max(value, 0), evidence.selection.length)
        quiet()
        showFrame()
    }

    func retryFrame() {
        guard allowed(), frameStage == .failed else { return }
        showFrame(retry: true, immediate: true)
    }

    func checkAgain() {
        guard allowed(), canCheckAgain, var shown = evidence, let place else { return }
        shown.saving.insert(place.stretch)
        evidence = shown
        watchForFrames(token: loadID)
    }

    @discardableResult
    func refreshFrames() async -> Bool {
        guard let context, let current = evidence, !current.saving.isEmpty, allowed() else {
            return false
        }
        let token = loadID
        var counts: [Int: Int] = [:]
        var grown: [Int: TimelineStretch] = [:]
        var fresh: [Int: [TimelineFrame]?] = [:]
        for index in current.saving.sorted() {
            let stretch = current.selection.stretches[index]
            do {
                let count = try await TimelineEvidence.probe(stretch, context: context)
                counts[index] = count
                if count != probes[index] { grown[index] = stretch }
            } catch is TimelineChanged {
                fresh[index] = .some(nil)
            } catch {
                continue
            }
        }
        if !grown.isEmpty,
            let found = try? await TimelineEvidence.frames(in: grown, context: context)
        {
            fresh.merge(found) { kept, _ in kept }
        }
        guard !Task.isCancelled, token == loadID, allowed(), var shown = evidence,
            shown.selection == current.selection
        else { return false }
        var grew = false
        var altered = false
        for (index, result) in fresh {
            guard let frames = result else {
                shown.saving.remove(index)
                probes[index] = nil
                if let newest = TimelineEvidence.newest(in: shown.selection.stretches[index]),
                    case .screen(let id) = newest.source
                {
                    shown.frames[index].removeAll { $0.momentID == id }
                }
                altered = true
                continue
            }
            probes[index] = counts[index]
            if shown.frames[index] != frames {
                shown.frames[index] = frames
                grew = true
            }
        }
        guard grew || altered else { return false }
        evidence = shown
        showFrame()
        return grew
    }

    func seek(toLine source: TimelineSource) {
        guard let target = evidence?.selection.offset(of: source) else { return }
        seek(to: target)
    }

    func step(by seconds: TimeInterval) {
        seek(to: offset + seconds)
    }

    func stepLine(_ delta: Int) {
        guard let evidence else { return }
        let starts = evidence.lines.compactMap { evidence.selection.offset(of: $0.source) }
        if delta > 0 {
            if let next = starts.first(where: { $0 > offset }) { seek(to: next) }
            return
        }
        guard let current = starts.last(where: { $0 <= offset }) else { return }
        let previous = offset - current > 1.5 ? nil : starts.last { $0 < current }
        seek(to: previous ?? current)
    }

    func askForSound() {
        guard sound == .muted, hasSpeech, allowed() else { return }
        sound = .asking
    }

    func cancelSound() {
        guard sound == .asking else { return }
        sound = .muted
    }

    func allowSound() {
        guard sound == .asking, allowed() else { return }
        sound = .on
        soundID = UUID()
        quiet()
        sounds = nil
    }

    func mute() {
        guard sound != .muted else { return }
        sound = .muted
        soundID = UUID()
        quiet()
        sounds = sounds.map { ($0.stretch, [:]) }
    }

    func toggleSound() {
        switch sound {
        case .muted: askForSound()
        case .asking: cancelSound()
        case .on: mute()
        }
    }

    func togglePlayback() {
        if playing { pause() } else { play() }
    }

    func play() {
        guard allowed(), !playing, let length = evidence?.selection.length, length > 0 else {
            return
        }
        if offset >= length { seek(to: 0) }
        sounds = nil
        playing = true
        let token = loadID
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in await self?.run(token: token) }
    }

    func pause() {
        playing = false
        preparing = false
        playbackTask?.cancel()
        playbackTask = nil
        quiet()
        sounds = nil
    }

    func settled() async {
        await frameTask?.value
    }

    func finished() async {
        await playbackTask?.value
        await reloadTask?.value
    }

    func watched() async {
        await refreshTask?.value
    }

    func stop() {
        canAccess = { false }
        sound = .muted
        soundID = UUID()
        loadID = UUID()
        imageID = UUID()
        playbackTask?.cancel()
        playbackTask = nil
        frameTask?.cancel()
        frameTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        if !reloading {
            reloadTask?.cancel()
            reloadTask = nil
        }
        quiet()
        sounds = nil
        playing = false
        preparing = false
        reader = MomentMovieReader()
        context = nil
        offloaded = nil
        items = []
        frame = nil
        image = nil
        frameLoading = false
        frameMessage = nil
        evidence = nil
        probes = [:]
        silent = []
        offset = 0
    }

    private func allowed() -> Bool {
        if canAccess() { return true }
        stop()
        return false
    }

    private func fail() {
        stop()
        loading = false
        message = "This timeline is no longer available."
    }

    private func quiet() {
        for source in sounding { sounds?.ready[source]?.stop() }
        sounding = []
    }

    private func watchForFrames(token: UUID) {
        refreshTask?.cancel()
        refreshTask = nil
        guard evidence?.saving.isEmpty == false else { return }
        let delay = refreshDelay
        let window = watchWindow
        refreshTask = Task { [weak self] in
            let clock = ContinuousClock()
            let cap = clock.now + window.hold + window.settle * 3
            var deadline = clock.now + window.hold + window.settle
            while clock.now < deadline {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, token == self.loadID, self.evidence?.saving.isEmpty == false
                else { return }
                if await self.refreshFrames() { deadline = min(cap, clock.now + window.settle) }
            }
            guard let self, !Task.isCancelled, token == self.loadID, var shown = self.evidence
            else { return }
            shown.saving = []
            self.evidence = shown
            self.refreshTask = nil
        }
    }

    private func showFrame(retry: Bool = false, immediate: Bool = false) {
        let next = place.flatMap { evidence?.frame(at: $0) }
        let stuck = retry && next != nil && image == nil && !frameLoading
        guard next != frame || stuck else { return }
        frame = next
        image = nil
        frameMessage = nil
        frameTask?.cancel()
        let token = UUID()
        imageID = token
        guard let next, let context else {
            frameLoading = false
            frameTask = nil
            return
        }
        frameLoading = true
        frameTask = Task { [weak self] in
            await self?.decode(next, token: token, context: context, immediate: immediate)
        }
    }

    private func decode(
        _ frame: TimelineFrame,
        token: UUID,
        context: CaptureContext,
        immediate: Bool
    ) async {
        do {
            if !playing, !immediate { try await Task.sleep(for: .milliseconds(65)) }
            guard !Task.isCancelled, token == imageID, allowed() else { return }
            let decoded = try await reader.image(
                frame: frame.record,
                momentID: frame.momentID,
                context: context,
                offloaded: offloaded
            )
            guard !Task.isCancelled, token == imageID, allowed() else { return }
            image = NSImage(cgImage: decoded, size: .zero)
            frameLoading = false
        } catch {
            guard !Task.isCancelled, token == imageID, allowed() else { return }
            frameLoading = false
            frameMessage = "This frame is no longer available."
        }
    }

    private func run(token: UUID) async {
        while !Task.isCancelled, token == loadID, playing {
            guard allowed(), let evidence, let place else { return }
            if sounds?.stretch != place.stretch {
                guard await prepare(place.stretch, token: token) else { return }
                continue
            }
            sync(at: place, in: evidence)
            guard let elapsed = try? await tick() else { return }
            guard !Task.isCancelled, token == loadID, playing, allowed() else { return }
            advance(by: elapsed)
        }
    }

    private func prepare(_ stretch: Int, token: UUID) async -> Bool {
        guard let evidence, let context else { return false }
        quiet()
        sounds = nil
        preparing = true
        defer {
            if token == loadID { preparing = false }
        }
        let periods = evidence.selection.stretches[stretch].periods
        let items = Dictionary(uniqueKeysWithValues: periods.map { ($0.source, $0.item) })
        let asked = soundID
        let wanted =
            sound == .on
            ? evidence.speech.filter { items[$0.key] != nil && !silent.contains($0.key) } : [:]
        do {
            let clips = try await TimelineClip.load(
                wanted,
                items: items,
                context: context,
                offloaded: offloaded
            )
            guard !Task.isCancelled, token == loadID, playing, allowed() else { return false }
            guard asked == soundID else { return true }
            var ready: [TimelineSource: any TimelineSound] = [:]
            for clip in clips {
                if let data = clip.data, let sound = try? makeSound(data) {
                    ready[clip.source] = sound
                } else {
                    silent.insert(clip.source)
                }
            }
            sounds = (stretch, ready)
            return true
        } catch is TimelineChanged {
            guard !Task.isCancelled, token == loadID, allowed() else { return false }
            pause()
            reloadTask = Task { [weak self] in await self?.reload() }
            return false
        } catch {
            guard !Task.isCancelled, token == loadID, allowed() else { return false }
            fail()
            return false
        }
    }

    private func reload() async {
        guard !Task.isCancelled, let context else { return }
        let kept = currentLine
        let audible = sound == .on
        reloading = true
        defer { reloading = false }
        await load(items: items, context: context, offloaded: offloaded, canAccess: canAccess)
        if audible, hasSpeech, canShow { sound = .on }
        if let kept { seek(toLine: kept) }
    }

    private func sync(at place: TimelinePlace, in evidence: TimelineEvidence) {
        guard let ready = sounds?.ready else { return }
        for period in evidence.selection.stretches[place.stretch].periods {
            guard let sound = ready[period.source] else { continue }
            let local = place.time.timeIntervalSince(period.start)
            let wanted = period.contains(place.time) && local < sound.duration
            if wanted, !sounding.contains(period.source) {
                if sound.play(from: local) {
                    sounding.insert(period.source)
                } else {
                    silent.insert(period.source)
                    sounds?.ready[period.source] = nil
                }
            } else if !wanted, sounding.contains(period.source) {
                sound.stop()
                sounding.remove(period.source)
            }
        }
    }

    private func advance(by elapsed: TimeInterval) {
        guard let selection = evidence?.selection, let place else { return }
        let end = selection.starts[place.stretch] + selection.stretches[place.stretch].length
        let next = offset + max(elapsed, 0)
        if next < end {
            offset = next
        } else {
            quiet()
            offset = min(end, selection.length)
            if end >= selection.length {
                playing = false
                playbackTask = nil
            }
        }
        showFrame()
    }
}
