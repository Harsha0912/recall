import AVFoundation
import AppKit
import Observation
import RecallAudio
import RecallCore
import RecallKit
import RecallScreen
import RecallStorage

typealias RecordingRestore = @MainActor () async throws -> Void
typealias RecordingRestoreLookup = @MainActor (String, CaptureContext) -> RecordingRestore?

@MainActor @Observable
final class MomentDetailModel {
    enum RestoreState {
        case available(RecordingRestore)
        case restoring
        case failed(RecordingRestore)
    }

    private(set) var restoreState: RestoreState?
    private var restoreLookup: RecordingRestoreLookup?
    private var restoreTask: Task<Void, Never>?
    var snapshot: MomentDetailSnapshot?
    var image: NSImage?
    var frameIndex = 0 {
        didSet {
            guard frameIndex != oldValue else { return }
            imageID = UUID()
            cancelRestore()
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
    private var loadID = UUID()
    private var imageID = UUID()
    private var reader = MomentMovieReader()
    private var playbackTask: Task<Void, Never>?

    var canShowDetails: Bool {
        snapshot != nil && message == nil && canAccess()
    }

    var frame: FrameRecord? {
        guard let frames = snapshot?.frames, frames.indices.contains(frameIndex) else { return nil }
        return frames[frameIndex]
    }

    func load(
        item: SearchItem,
        context: CaptureContext,
        restoreLookup: RecordingRestoreLookup? = nil,
        canAccess: @escaping @MainActor () -> Bool = { true },
        now: Date = Date(),
        wait: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard !Task.isCancelled, canAccess() else { return }
        stop()
        self.canAccess = canAccess
        self.restoreLookup = restoreLookup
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
            case .audio(let record):
                await loadAudio(record: record, context: context, token: token)
            }
        } catch {
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            stop()
            loading = false
            message = "This moment is no longer available."
        }
    }

    func loadFrame(context: CaptureContext) async {
        guard !Task.isCancelled, let momentID, canAccess() else { return }
        cancelRestore()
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
            let decoded = try await reader.image(frame: frame, momentID: momentID, context: context)
            guard !Task.isCancelled, token == imageID, canAccess() else { return }
            image = NSImage(cgImage: decoded, size: .zero)
            frameLoading = false
        } catch {
            guard !Task.isCancelled, token == imageID, canAccess() else { return }
            frameLoading = false
            if offerRestore(error, context: context) {
                previewMessage = "This recording is in Google Drive."
            } else {
                previewMessage = "This frame is no longer available."
            }
        }
    }

    private func loadAudio(record: TranscriptRecord, context: CaptureContext, token: UUID) async {
        do {
            let (range, data) = try await Task.detached(priority: .userInitiated) {
                guard let id = record.audioSegmentID,
                    let segment = try context.database.audioSegments.segment(id: id),
                    let range = MomentDetailTimeline.audioRange(
                        record: record,
                        segment: segment,
                        duration: segment.endedAt.timeIntervalSince(segment.startedAt)
                    )
                else { throw CocoaError(.fileReadCorruptFile) }
                return (range, try context.readPreview(segment.file))
            }.value
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            let clip = try await BoundedAudio.clip(data: data, range: range)
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            let audio = try AVAudioPlayer(data: clip)
            guard audio.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            player = audio
            audioRange = 0...audio.duration
            position = 0
        } catch {
            guard !Task.isCancelled, token == loadID, canAccess() else { return }
            if offerRestore(error, context: context) {
                audioMessage = "This recording is in Google Drive."
            } else {
                audioMessage = "Audio is no longer available. Your transcript is still here."
            }
        }
    }

    private func offerRestore(_ error: any Error, context: CaptureContext) -> Bool {
        guard let missing = error as? MissingRecording,
            let action = restoreLookup?(missing.file, context)
        else { return false }
        restoreState = .available(action)
        return true
    }

    @discardableResult
    func restore(item: SearchItem, context: CaptureContext) -> Task<Void, Never>? {
        let action: RecordingRestore
        switch restoreState {
        case .available(let retry), .failed(let retry): action = retry
        case .restoring, nil: return nil
        }
        restoreState = .restoring
        let task = Task {
            do {
                try Task.checkCancellation()
                try await action()
                guard !Task.isCancelled else { return }
                restoreTask = nil
                restoreState = nil
                switch item.source {
                case .screen:
                    await loadFrame(context: context)
                case .audio(let record):
                    audioMessage = nil
                    await loadAudio(record: record, context: context, token: loadID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                restoreTask = nil
                restoreState = .failed(action)
            }
        }
        restoreTask = task
        return task
    }

    private func cancelRestore() {
        restoreTask?.cancel()
        restoreTask = nil
        restoreState = nil
    }

    func togglePlayback() {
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
            if position >= range.upperBound { seek(to: range.lowerBound) }
            playback = PreviewAudioGate.shared.start { player.play() }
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
        cancelRestore()
        restoreLookup = nil
        canAccess = { false }
        momentID = nil
        waitingForFrames = false
        frameLoading = false
        loadID = UUID()
        imageID = UUID()
        reader = MomentMovieReader()
        playbackTask?.cancel()
        playbackTask = nil
        player?.stop()
        player = nil
        audioRange = nil
        playback = nil
        image = nil
        snapshot = nil
    }
}
