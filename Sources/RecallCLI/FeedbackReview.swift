import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import RecallCore
import RecallScreen
import RecallStorage
import UniformTypeIdentifiers

protocol FeedbackStore: Sendable {
    func audioClips(from start: Date, to end: Date) throws -> [AudioSegment]
    func audioClip(id: Int64) throws -> AudioSegment?
    func speech(from start: Date, to end: Date) throws -> [TranscriptRecord]
    func frames(from start: Date, to end: Date) throws -> [FrameRecord]
    func videoSegment(id: Int64) throws -> VideoSegment?
    func moment(rowID: Int64) throws -> Moment?
    func moments(from start: Date, to end: Date) throws -> [Moment]
    func image(of frame: FrameRecord) async throws -> CGImage
}

struct RecordedFeedbackStore: FeedbackStore {
    let database: RecallDatabase
    let media: @Sendable () throws -> EncryptedFileStore

    func audioClips(from start: Date, to end: Date) throws -> [AudioSegment] {
        try database.audioSegments.segments(from: start, to: end)
    }

    func audioClip(id: Int64) throws -> AudioSegment? {
        try database.audioSegments.segment(id: id)
    }

    func speech(from start: Date, to end: Date) throws -> [TranscriptRecord] {
        try database.transcripts.segments(from: start, to: end)
    }

    func frames(from start: Date, to end: Date) throws -> [FrameRecord] {
        try database.video.frames(from: start, to: end)
    }

    func videoSegment(id: Int64) throws -> VideoSegment? {
        try database.video.segment(id: id)
    }

    func moment(rowID: Int64) throws -> Moment? {
        try database.moments.moments(rowIDs: [rowID])[rowID]
    }

    func moments(from start: Date, to end: Date) throws -> [Moment] {
        try database.moments.moments(from: start, to: end, withText: false)
    }

    func image(of frame: FrameRecord) async throws -> CGImage {
        guard let segment = try database.video.segment(id: frame.videoSegmentID) else {
            throw FrameReaderError.segmentMissing(frame.videoSegmentID)
        }
        try ExactFrameImage.validate(frame, segment: segment, database: database)
        let movie = MemoryMovie(data: try media().read(segment.file))
        let image = try await movie.image(
            milliseconds: frame.offsetMilliseconds,
            elapsed: frame.capturedAt.timeIntervalSince(segment.startedAt)
        )
        guard try database.video.segment(id: frame.videoSegmentID) == segment else {
            throw FrameReaderError.unverifiedFrame
        }
        try ExactFrameImage.validate(frame, segment: segment, database: database)
        return image
    }
}

final class MemoryMovie: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let data: Data

    init(data: Data) { self.data = data }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = UTType.mpeg4Movie.identifier
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let read = request.dataRequest {
            let offset = read.currentOffset > 0 ? read.currentOffset : read.requestedOffset
            guard offset >= 0, offset <= Int64(data.count) else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            let requestedEnd = read.requestedOffset + Int64(read.requestedLength)
            let end =
                read.requestsAllDataToEndOfResource
                ? data.count : Int(min(Int64(data.count), max(offset, requestedEnd)))
            read.respond(with: data.subdata(in: Int(offset)..<end))
        }
        request.finishLoading()
        return true
    }

    func image(milliseconds: Int, elapsed: TimeInterval) async throws -> CGImage {
        guard let url = URL(string: "recall-memory://feedback/movie.mp4") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(
            self,
            queue: DispatchQueue(label: "recall.feedback.memory")
        )
        let image = try await ExactFrameImage.image(
            in: asset,
            milliseconds: milliseconds,
            elapsed: elapsed
        )
        return withExtendedLifetime(self) { image }
    }
}

struct FeedbackPolicy: Sendable {
    var exclusions: ExclusionList
    var hiddenFromAI: ShareFilter
    var visualRecordOff: Bool
    var settingsChangedAt: Date?

    init(config: RecallConfig, settingsChangedAt: Date? = nil) {
        self.settingsChangedAt = settingsChangedAt
        exclusions = config.exclusions
        hiddenFromAI = config.claudeHidden
        visualRecordOff = config.visualRecord.enabled == false
    }
}

enum Withheld: Error, Equatable, Sendable {
    case crossesEdge
    case sourceMissing
    case sourceAmbiguous
    case excluded
    case hiddenFromAI
    case deleted
    case missing
    case unreadable
    case visualRecordOff
    case severalDisplays([UInt32])
    case sameInstant
    case unprovenApp
    case otherDisplay

    var line: String {
        switch self {
        case .crossesEdge: "crosses the selection edge"
        case .sourceMissing: "its source is missing"
        case .sourceAmbiguous: "its source is ambiguous"
        case .excluded: "the app or site is excluded"
        case .hiddenFromAI: "the app or site is hidden from AI apps"
        case .deleted: "its video was deleted"
        case .missing: "no frame is stored"
        case .unreadable: "the frame could not be read"
        case .visualRecordOff: "the visual record is turned off"
        case .severalDisplays(let ids):
            "several displays were recorded (\(ids.map(String.init).joined(separator: ", "))); pass --display"
        case .sameInstant: "two frames share one instant"
        case .unprovenApp: "the front app at that instant is not proven"
        case .otherDisplay: "another display was recorded at the same time"
        }
    }
}

struct SpeechLine: Equatable, Sendable {
    let interval: DateInterval
    let speaker: String?
    let text: Result<String, Withheld>
}

enum SpeechSpan: Equatable, Sendable {
    case gap(DateInterval)
    case clip(id: Int64, recorded: DateInterval, shown: DateInterval, lines: [SpeechLine])
}

struct SpeechTrack: Equatable, Sendable {
    let stream: AudioStream
    let spans: [SpeechSpan]
    let unlinked: [SpeechLine]
}

enum ScreenPhase: String, CaseIterable, Sendable {
    case before = "Before"
    case during = "Latest at or before the mark"
    case after = "After"
}

struct ScreenSample: Equatable, Sendable {
    let phase: ScreenPhase
    let frameID: Int64
    let capturedAt: Date
    let displayID: UInt32
    let appName: String
    let png: Data
}

enum ScreenEvidence: Equatable, Sendable {
    case notRequested
    case withheld(Withheld)
    case incomplete([ScreenPhase: Withheld])
    case samples([ScreenSample])
}

struct FeedbackReview: Equatable, Sendable {
    let selection: FeedbackSelection
    let tracks: [SpeechTrack]
    let screen: ScreenEvidence

    static let clipTolerance: TimeInterval = 0.001
    static let imageWidth = 960

    static func make(
        selection: FeedbackSelection,
        frames: Bool,
        display: UInt32?,
        store: any FeedbackStore,
        policy: FeedbackPolicy
    ) async throws -> FeedbackReview {
        FeedbackReview(
            selection: selection,
            tracks: try speech(selection: selection, store: store),
            screen: frames
                ? try await screen(
                    selection: selection,
                    display: display,
                    store: store,
                    policy: policy
                )
                : .notRequested
        )
    }

    static func speech(selection: FeedbackSelection, store: any FeedbackStore) throws
        -> [SpeechTrack]
    {
        let clips = try store.audioClips(from: selection.from, to: selection.until)
            .filter { $0.endedAt > selection.from && $0.startedAt < selection.until }
            .compactMap { clip in clip.id.map { (id: $0, clip: clip) } }
        let records = try store.speech(from: selection.from, to: selection.until)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var byClip: [Int64: [SpeechLine]] = [:]
        var unlinked: [AudioStream: [SpeechLine]] = [:]
        for record in records {
            let interval = DateInterval(
                start: record.startedAt,
                end: max(record.startedAt, record.endedAt)
            )
            let source = try record.audioSegmentID.flatMap { id in
                try clips.first { $0.id == id }?.clip ?? store.audioClip(id: id)
            }
            let problem: Withheld?
            if let source, source.id != nil {
                let fits =
                    source.stream == record.stream
                    && interval.start >= source.startedAt.addingTimeInterval(-clipTolerance)
                    && interval.end <= source.endedAt.addingTimeInterval(clipTolerance)
                problem = fits ? nil : .sourceAmbiguous
            } else {
                problem = .sourceMissing
            }
            if let problem {
                unlinked[record.stream, default: []].append(
                    SpeechLine(interval: interval, speaker: nil, text: .failure(problem))
                )
                continue
            }
            let shown =
                selection.contains(interval)
                ? Result<String, Withheld>.success(record.text) : .failure(.crossesEdge)
            guard let clipID = source?.id else { continue }
            byClip[clipID, default: []].append(
                SpeechLine(interval: interval, speaker: record.speaker, text: shown)
            )
        }
        return AudioStream.allCases.map { stream in
            var spans: [SpeechSpan] = []
            var cursor = selection.from
            let mine = clips.filter { $0.clip.stream == stream }.sorted {
                ($0.clip.startedAt, $0.id) < ($1.clip.startedAt, $1.id)
            }
            for (id, clip) in mine {
                let shown = DateInterval(
                    start: max(clip.startedAt, selection.from),
                    end: min(clip.endedAt, selection.until)
                )
                if cursor < shown.start {
                    spans.append(.gap(DateInterval(start: cursor, end: shown.start)))
                }
                let lines = (byClip[id] ?? []).sorted {
                    $0.interval.start < $1.interval.start
                }
                spans.append(
                    .clip(
                        id: id,
                        recorded: DateInterval(start: clip.startedAt, end: clip.endedAt),
                        shown: shown,
                        lines: lines
                    )
                )
                cursor = max(cursor, shown.end)
            }
            if cursor < selection.until {
                spans.append(.gap(DateInterval(start: cursor, end: selection.until)))
            }
            let loose = (unlinked[stream] ?? []).sorted { $0.interval.start < $1.interval.start }
            return SpeechTrack(stream: stream, spans: spans, unlinked: loose)
        }
    }

    static func screen(
        selection: FeedbackSelection,
        display: UInt32?,
        store: any FeedbackStore,
        policy: FeedbackPolicy
    ) async throws -> ScreenEvidence {
        if policy.visualRecordOff { return .withheld(.visualRecordOff) }
        let all = try store.frames(from: selection.from, to: selection.until)
            .filter { $0.id != nil && (display == nil || $0.displayID == display) }
        let displays = Set(all.map(\.displayID)).sorted()
        if displays.count > 1 { return .withheld(.severalDisplays(displays)) }
        let beforeMark = all.filter { $0.capturedAt <= selection.at }
        let earlier = all.filter { $0.capturedAt < selection.at }
        let chosen: [ScreenPhase: FrameRecord?] = [
            .during: beforeMark.max { $0.capturedAt < $1.capturedAt },
            .before: earlier.min { $0.capturedAt < $1.capturedAt },
            .after: all.filter { $0.capturedAt > selection.at }.max {
                $0.capturedAt < $1.capturedAt
            },
        ]
        var problems: [ScreenPhase: Withheld] = [:]
        var allowed: [(ScreenPhase, Int64, FrameRecord, Moment)] = []
        for phase in ScreenPhase.allCases {
            guard let frame = chosen[phase] ?? nil else {
                problems[phase] = .missing
                continue
            }
            if phase == .before, frame.id == chosen[.during]??.id {
                problems[phase] = .missing
                continue
            }
            if all.filter({ $0.capturedAt == frame.capturedAt }).count > 1 {
                problems[phase] = .sameInstant
                continue
            }
            switch try check(frame, store: store, policy: policy) {
            case .success(let moment):
                if let id = frame.id { allowed.append((phase, id, frame, moment)) }
            case .failure(let reason): problems[phase] = reason
            }
        }
        guard problems.isEmpty else { return .incomplete(problems) }
        var samples: [ScreenSample] = []
        for (phase, id, frame, moment) in allowed {
            let png: Data
            do {
                guard let encoded = encode(try await store.image(of: frame)) else {
                    return .incomplete([phase: .unreadable])
                }
                png = encoded
            } catch FrameReaderError.segmentMissing {
                return .incomplete([phase: .deleted])
            } catch {
                return .incomplete([phase: .unreadable])
            }
            samples.append(
                ScreenSample(
                    phase: phase,
                    frameID: id,
                    capturedAt: frame.capturedAt,
                    displayID: frame.displayID,
                    appName: moment.appName,
                    png: png
                )
            )
        }
        return .samples(samples)
    }

    static func check(_ frame: FrameRecord, store: any FeedbackStore, policy: FeedbackPolicy)
        throws -> Result<Moment, Withheld>
    {
        guard let segment = try store.videoSegment(id: frame.videoSegmentID) else {
            return .failure(.deleted)
        }
        guard segment.displayID == frame.displayID,
            segment.startedAt <= frame.capturedAt, frame.capturedAt <= segment.endedAt
        else { return .failure(.sourceAmbiguous) }
        guard let rowID = frame.momentRowID, let linked = try store.moment(rowID: rowID) else {
            return .failure(.sourceMissing)
        }
        let captured = frame.capturedAt
        let allowance = PendingMediaRows.momentLinkAllowance
        func seenUntil(_ moment: Moment) -> Date {
            max(moment.timestamp, moment.updatedAt ?? .distantPast)
        }
        let nearby = try store.moments(
            from: captured - MomentStore.onScreenLimit,
            to: captured.addingTimeInterval(allowance + 0.001)
        )
        guard
            let inEffect = nearby.filter({ $0.timestamp <= captured })
                .max(by: { $0.timestamp < $1.timestamp }),
            seenUntil(inEffect).addingTimeInterval(allowance) >= captured
        else { return .failure(.unprovenApp) }
        let window = nearby.filter {
            $0.timestamp <= captured + allowance && seenUntil($0) >= captured - allowance
        }
        for moment in window + [linked] {
            if OwnApp.isRecall(moment.bundleID), let changed = policy.settingsChangedAt,
                min(moment.timestamp, captured) <= changed
            {
                return .failure(.hiddenFromAI)
            }
            if policy.exclusions.exclusionReason(
                bundleID: moment.bundleID,
                windowTitle: moment.windowTitle,
                url: moment.url
            ) != nil {
                return .failure(.excluded)
            }
            if policy.hiddenFromAI.hides(
                bundleID: moment.bundleID,
                url: moment.url,
                at: min(moment.timestamp, captured),
                through: max(seenUntil(moment), captured)
            ) {
                return .failure(.hiddenFromAI)
            }
        }
        guard window.contains(where: { $0.id == linked.id }) else {
            return .failure(.sourceAmbiguous)
        }
        guard !inEffect.bundleID.isEmpty,
            window.allSatisfy({ $0.bundleID.lowercased() == inEffect.bundleID.lowercased() })
        else { return .failure(.unprovenApp) }
        let concurrent = try store.frames(from: captured - allowance, to: captured + allowance)
        guard concurrent.allSatisfy({ $0.displayID == frame.displayID }) else {
            return .failure(.otherDisplay)
        }
        return .success(inEffect)
    }

    static func encode(_ image: CGImage) -> Data? {
        let width = min(image.width, imageWidth)
        let height = max(1, image.height * width / max(1, image.width))
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else { return nil }
        CGImageDestinationAddImage(destination, scaled, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
