import AVFoundation
import AppKit
import Observation
import RecallAudio
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

@MainActor @Observable
final class MomentDetailModel {
    var snapshot: MomentDetailSnapshot?
    var image: NSImage?
    private(set) var scrubRevision: UUID?
    private(set) var frameIndex = 0 {
        didSet {
            guard frameIndex != oldValue else { return }
            image = nil
            frameLoading = frame != nil
            imageID = UUID()
        }
    }
    var loading = true
    var frameLoading = false
    private(set) var waitingForFrames = false
    private var momentID: UUID?
    private var canAccess: @MainActor () -> Bool = { false }
    var message: String?
    var previewMessage: String?
    var audioMessage: String?
    private var playback: PreviewAudioGate.Playback?
    var playing: Bool { playback != nil }
    var position: TimeInterval = 0
    var audioRange: ClosedRange<TimeInterval>?
    private var player: AVAudioPlayer?
    private var playerSegment: AudioSegment?
    private var startRequest: UUID?
    private var loadID = UUID()
    private var imageID = UUID()
    private var reader = MomentMovieReader()
    private var offloaded: OffloadedMedia?
    private var playbackTask: Task<Void, Never>?

    var canShowDetails: Bool {
        snapshot != nil && message == nil && canAccess()
    }

    var frame: FrameRecord? {
        guard let frames = snapshot?.frames, frames.indices.contains(frameIndex) else { return nil }
        return frames[frameIndex]
    }

    static let frameCaption = "Nearby frame"

    var frameAccessibilityLabel: String? {
        guard canShowDetails, image != nil, let frame else { return nil }
        let time = frame.capturedAt.formatted(date: .abbreviated, time: .standard)
        return "\(Self.frameCaption), \(time). The captured text may differ."
    }

    func load(
        item: SearchItem,
        context: CaptureContext,
        offloaded: OffloadedMedia? = nil,
        canAccess: @escaping @MainActor () -> Bool = { true },
        now: Date = Date(),
        wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard !Task.isCancelled, canAccess() else { return }
        stop()
        self.canAccess = canAccess
        self.offloaded = offloaded
        let token = UUID()
        loadID = token
        defer {
            if token == loadID, Task.isCancelled || !canAccess() { stop() }
        }
        loading = true
        message = nil
        previewMessage = nil
        audioMessage = nil
        do {
            let loaded = try await MomentDetailSnapshot.load(item: item, context: context)
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            snapshot = loaded
            loading = false
            switch item.source {
            case .screen(let moment):
                momentID = moment.id
                var frames = loaded.frames
                if frames.isEmpty, context.visualRecord.enabled {
                    let age = now.timeIntervalSince(moment.timestamp)
                    let segment = FrameRecorder.segmentDuration(
                        environment: ProcessInfo.processInfo.environment
                    )
                    var remaining = age >= 0 ? segment + 30 - age : 0
                    while frames.isEmpty, remaining > 0 {
                        waitingForFrames = true
                        let delay = min(5, remaining)
                        try await wait(.seconds(delay))
                        guard !Task.isCancelled, token == loadID, canAccess() else { return }
                        remaining -= delay
                        frames = try await MomentDetailSnapshot.frames(
                            for: moment,
                            database: context.database
                        )
                        guard !Task.isCancelled, token == loadID, canAccess() else { return }
                    }
                    waitingForFrames = false
                    snapshot?.frames = frames
                }
                frameIndex =
                    frames.indices.min {
                        abs(frames[$0].capturedAt.timeIntervalSince(item.time))
                            < abs(frames[$1].capturedAt.timeIntervalSince(item.time))
                    } ?? 0
                await loadFrame(context: context)
            case .audio:
                if let record = loaded.selectedTranscript {
                    await loadAudio(record: record, context: context, token: token)
                }
            }
        } catch {
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            unavailable()
        }
    }

    private func unavailable() {
        stop()
        loading = false
        message = "This moment is no longer available."
    }

    func scrub(to index: Int) {
        guard index != frameIndex, canShowDetails, snapshot?.frames.indices.contains(index) == true
        else { return }
        frameIndex = index
        scrubRevision = UUID()
    }

    func loadFrame(context: CaptureContext) async {
        guard !Task.isCancelled, let momentID, canAccess() else { return }
        let token = UUID()
        imageID = token
        image = nil
        previewMessage = nil
        guard let frame else {
            frameLoading = false
            previewMessage = "No saved preview for this moment."
            return
        }
        frameLoading = true
        do {
            try await Task.sleep(for: .milliseconds(65))
            guard token == imageID, canAccess() else { return }
            let decoded = try await reader.image(
                frame: frame,
                momentID: momentID,
                context: context,
                offloaded: offloaded
            )
            guard !Task.isCancelled, token == imageID, canAccess() else { return }
            image = NSImage(cgImage: decoded, size: .zero)
            frameLoading = false
        } catch {
            guard !Task.isCancelled, token == imageID, canAccess() else { return }
            frameLoading = false
            previewMessage = "This frame is no longer available."
        }
    }

    private func loadAudio(record: TranscriptRecord, context: CaptureContext, token: UUID) async {
        let database = context.database
        do {
            let selection = try await MomentDetailSnapshot.audioSelection(
                for: record,
                database: database
            )
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            guard let segment = selection.segment, let id = segment.id,
                let range = MomentDetailTimeline.audioRange(
                    record: record,
                    segment: segment,
                    duration: segment.endedAt.timeIntervalSince(segment.startedAt)
                )
            else { throw CocoaError(.fileReadCorruptFile) }
            if let offloaded {
                try await offloaded.ensure(segment.file) {
                    try database.audioSegments.segment(id: id) == segment
                }
                guard await validateAudio(segment, record: record, context: context, token: token)
                else { return }
            }
            let data = try await Task.detached(priority: .userInitiated) {
                try context.mediaFiles.store().read(segment.file)
            }.value
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            let clip = try await BoundedAudio.clip(data: data, range: range)
            guard await validateAudio(segment, record: record, context: context, token: token)
            else { return }
            let audio = try AVAudioPlayer(data: clip)
            guard audio.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            player = audio
            playerSegment = segment
            audioRange = 0...audio.duration
            position = 0
        } catch {
            _ = await validateAudio(nil, record: record, context: context, token: token)
        }
    }

    private func validateAudio(
        _ segment: AudioSegment?,
        record: TranscriptRecord,
        context: CaptureContext,
        token: UUID,
        request: UUID? = nil
    ) async -> Bool {
        guard !Task.isCancelled, token == loadID, canAccess() else { return false }
        let selection = try? await MomentDetailSnapshot.audioSelection(
            for: record,
            database: context.database
        )
        guard !Task.isCancelled, token == loadID, request == startRequest else { return false }
        guard canAccess() else {
            stop()
            return false
        }
        guard let selection else {
            unavailable()
            return false
        }
        snapshot?.selectedTranscript = selection.record
        guard let segment, selection.segment == segment else {
            player = nil
            playerSegment = nil
            audioRange = nil
            audioMessage = "Audio is no longer available. Your transcript is still here."
            return false
        }
        return true
    }

    func togglePlayback(
        context: CaptureContext,
        play: (AVAudioPlayer) -> Bool = { $0.play() }
    ) async {
        guard canAccess() else {
            stop()
            return
        }
        guard let player, let range = audioRange else { return }
        if playing {
            player.pause()
            playback = nil
            playbackTask?.cancel()
        } else {
            guard startRequest == nil else {
                startRequest = nil
                return
            }
            guard let segment = playerSegment, let record = snapshot?.selectedTranscript else {
                return
            }
            let request = UUID()
            startRequest = request
            defer { if startRequest == request { startRequest = nil } }
            guard
                await validateAudio(
                    segment,
                    record: record,
                    context: context,
                    token: loadID,
                    request: request
                ), player === self.player
            else { return }
            if position >= range.upperBound { seek(to: range.lowerBound) }
            playback = PreviewAudioGate.shared.start { play(player) }
            guard playing else {
                audioRange = nil
                audioMessage = "This audio could not be played."
                return
            }
            playbackTask?.cancel()
            playbackTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    guard let self, let player = self.player, let range = self.audioRange else {
                        return
                    }
                    guard self.canAccess() else {
                        self.stop()
                        return
                    }
                    self.position = min(player.currentTime, range.upperBound)
                    if player.currentTime >= range.upperBound || !player.isPlaying {
                        self.position = range.upperBound
                        player.pause()
                        self.playback = nil
                        return
                    }
                }
            }
        }
    }

    func seek(to value: TimeInterval) {
        guard let range = audioRange else { return }
        position = min(max(value, range.lowerBound), range.upperBound)
        player?.currentTime = position
    }

    func stop() {
        canAccess = { false }
        momentID = nil
        scrubRevision = nil
        waitingForFrames = false
        frameLoading = false
        loadID = UUID()
        imageID = UUID()
        reader = MomentMovieReader()
        offloaded = nil
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
        playerSegment = nil
        startRequest = nil
        audioRange = nil
        playback = nil
        image = nil
        snapshot = nil
    }
}
