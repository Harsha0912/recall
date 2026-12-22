import AppKit
import RecallKit
import RecallStorage

@MainActor
final class SearchPictures {
    struct Key: Hashable {
        let row: PanelRowKey
        let time: Date

        init(_ item: SearchItem) {
            row = item.rowKey
            time = item.time
        }
    }

    struct Picture: Sendable {
        let image: CGImage
        let frame: FrameRecord
    }

    typealias Load = @Sendable (SearchItem) async -> Picture?

    nonisolated static let size = CGSize(width: 72, height: 45)
    static let limit = 80
    static let retryAfter: TimeInterval = 20

    private struct Entry {
        var image: NSImage?
        var frame: FrameRecord?
        var checked: TimeInterval
    }

    var changed: @MainActor () -> Void = {}
    var changing: @MainActor () -> Void = {}
    private(set) var frames: [FrameRecord] = []
    private let load: Load
    private let allowed: @MainActor () -> Bool
    private let clock: @MainActor () -> TimeInterval
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var wanted: [SearchItem] = []
    private var current: Key?
    private var listed: Set<Key>?
    private var worker: Task<Void, Never>?

    init(
        load: @escaping Load,
        allowed: @escaping @MainActor () -> Bool,
        clock: @escaping @MainActor () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.load = load
        self.allowed = allowed
        self.clock = clock
    }

    convenience init(context: CaptureContext, allowed: @escaping @MainActor () -> Bool) {
        let reader = SearchPictureReader(context: context)
        self.init(load: { await reader.picture(for: $0) }, allowed: allowed)
    }

    var isLoading: Bool { worker != nil }

    func show(_ items: [SearchItem]) {
        let next = items.compactMap { entries[Key($0)]?.frame }
        guard next != frames else { return }
        frames = next
        changing()
    }

    func image(for item: SearchItem) -> NSImage? {
        allowed() ? entries[Key(item)]?.image : nil
    }

    func want(_ items: [SearchItem]) {
        let now = clock()
        wanted = items.filter { item in
            let key = Key(item)
            guard key != current else { return false }
            guard let entry = entries[key] else { return true }
            return entry.image == nil && now - entry.checked >= Self.retryAfter
        }
        guard worker == nil, !wanted.isEmpty else { return }
        worker = Task(priority: .utility) { [weak self] in await self?.work() }
        changing()
    }

    func keepOnly(_ items: [SearchItem]) {
        let kept = Set(items.map(Key.init))
        wanted.removeAll { !kept.contains(Key($0)) }
        order.removeAll { !kept.contains($0) }
        entries = entries.filter { kept.contains($0.key) }
        listed = kept
    }

    func clear() {
        worker?.cancel()
        worker = nil
        current = nil
        wanted = []
        entries = [:]
        order = []
    }

    func settled() async { await worker?.value }

    private func work() async {
        while !Task.isCancelled, allowed(), !wanted.isEmpty {
            let item = wanted.removeFirst()
            current = Key(item)
            let picture = await load(item)
            guard !Task.isCancelled else { return }
            current = nil
            guard allowed() else { break }
            guard listed?.contains(Key(item)) ?? true else { continue }
            keep(picture, for: Key(item))
            if picture != nil { changed() }
        }
        worker = nil
        changing()
    }

    private func keep(_ picture: Picture?, for key: Key) {
        if entries[key] == nil { order.append(key) }
        entries[key] = Entry(
            image: picture.map { NSImage(cgImage: $0.image, size: .zero) },
            frame: picture?.frame,
            checked: clock()
        )
        while order.count > Self.limit { entries[order.removeFirst()] = nil }
    }
}

actor SearchPictureReader {
    private let context: CaptureContext
    private let movies = MomentMovieReader()

    init(context: CaptureContext) { self.context = context }

    func picture(for item: SearchItem) async -> SearchPictures.Picture? {
        do {
            guard let found = try await frame(for: item) else { return nil }
            let image = try await movies.image(
                frame: found.record,
                momentID: found.momentID,
                context: context
            )
            try Task.checkCancellation()
            return Self.small(image).map {
                SearchPictures.Picture(image: $0, frame: found.record)
            }
        } catch {
            return nil
        }
    }

    private func frame(for item: SearchItem) async throws -> TimelineFrame? {
        guard let saved = try TimelineEvidence.stored(item.source, database: context.database)
        else {
            return nil
        }
        switch saved {
        case .screen(let moment):
            guard TimelineEvidence.continues(saved, from: item.source) else { return nil }
            let frames = try await MomentDetailSnapshot.frames(
                for: moment,
                database: context.database
            )
            return frames.min {
                abs($0.capturedAt.timeIntervalSince(moment.timestamp))
                    < abs($1.capturedAt.timeIntervalSince(moment.timestamp))
            }.map { TimelineFrame(record: $0, momentID: moment.id) }
        case .audio(let record):
            guard record.endedAt > record.startedAt else { return nil }
            let screen = try await TimelineEvidence.screen(
                during: RecentReplayWindow(start: record.startedAt, end: record.endedAt),
                context: context
            )
            return screen.frame(at: record.startedAt)
        }
    }

    static func small(_ image: CGImage) -> CGImage? {
        let target = SearchPictures.size
        let scale = max(
            target.width * 2 / CGFloat(image.width),
            target.height * 2 / CGFloat(image.height)
        )
        let width = Int((CGFloat(image.width) * scale).rounded())
        let height = Int((CGFloat(image.height) * scale).rounded())
        guard width > 0, height > 0,
            let canvas = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
                    ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return canvas.makeImage()
    }
}
