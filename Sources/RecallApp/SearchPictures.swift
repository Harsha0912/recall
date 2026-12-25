import AppKit
import RecallCore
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

    struct Shown: Sendable {
        let item: SearchItem
        let frame: FrameRecord
    }

    typealias Load = @Sendable (SearchItem) async -> Picture?
    typealias Check = @Sendable ([Shown]) async -> [Bool]

    nonisolated static let size = CGSize(width: 72, height: 45)
    static let limit = 80
    static let retryAfter: TimeInterval = 20
    nonisolated static let recheck: Duration = .milliseconds(500)

    private struct Entry {
        var image: NSImage?
        var shown: Shown?
        var checked: TimeInterval
    }

    var changed: @MainActor () -> Void = {}
    var changing: @MainActor () -> Void = {}
    private(set) var frames: [FrameRecord] = []
    private let load: Load
    private let check: Check
    private let recheck: Duration
    private let allowed: @MainActor () -> Bool
    private let clock: @MainActor () -> TimeInterval
    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var wanted: [SearchItem] = []
    private var current: Key?
    private var listed: Set<Key>?
    private var worker: Task<Void, Never>?
    private var watcher: Task<Void, Never>?

    init(
        load: @escaping Load,
        check: @escaping Check = { $0.map { _ in true } },
        recheck: Duration = SearchPictures.recheck,
        allowed: @escaping @MainActor () -> Bool,
        clock: @escaping @MainActor () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.load = load
        self.check = check
        self.recheck = recheck
        self.allowed = allowed
        self.clock = clock
    }

    convenience init(context: CaptureContext, allowed: @escaping @MainActor () -> Bool) {
        let reader = SearchPictureReader(context: context)
        self.init(
            load: { await reader.picture(for: $0) },
            check: { await reader.areSaved($0) },
            allowed: allowed
        )
    }

    var isLoading: Bool { worker != nil }

    func show(_ items: [SearchItem]) {
        let next = items.compactMap { entries[Key($0)]?.shown?.frame }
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
        watcher?.cancel()
        watcher = nil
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
            keep(picture, for: item)
            if picture != nil { changed() }
        }
        worker = nil
        changing()
    }

    func dropDeleted() async {
        let shown = order.compactMap { entries[$0]?.shown }
        guard !shown.isEmpty else { return }
        let saved = await check(shown)
        guard !Task.isCancelled else { return }
        let gone = zip(shown, saved).filter { !$0.1 }.map(\.0)
        var dropped = false
        for row in gone {
            let key = Key(row.item)
            guard entries[key]?.shown?.frame == row.frame else { continue }
            if !dropped { changing() }
            dropped = true
            entries[key] = Entry(checked: clock())
        }
        if dropped { changed() }
    }

    private func watch() {
        guard watcher == nil else { return }
        watcher = Task { [weak self, recheck] in
            while !Task.isCancelled,
                self?.entries.contains(where: { $0.value.shown != nil }) == true
            {
                try? await Task.sleep(for: recheck)
                guard !Task.isCancelled else { return }
                await self?.dropDeleted()
            }
            if !Task.isCancelled { self?.watcher = nil }
        }
    }

    private func keep(_ picture: Picture?, for item: SearchItem) {
        let key = Key(item)
        if entries[key] == nil { order.append(key) }
        entries[key] = Entry(
            image: picture.map { NSImage(cgImage: $0.image, size: .zero) },
            shown: picture.map { Shown(item: item, frame: $0.frame) },
            checked: clock()
        )
        while order.count > Self.limit { entries[order.removeFirst()] = nil }
        if picture != nil { watch() }
    }
}

actor SearchPictureReader {
    private static let darkestShown: UInt8 = 3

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

    func areSaved(_ shown: [SearchPictures.Shown]) -> [Bool] {
        let database = context.database
        return shown.map { row in
            guard let id = row.frame.id, let saved = try? database.video.frame(id: id) else {
                return false
            }
            return saved == row.frame
                && TimelineEvidence.isSaved(row.item.source, database: database)
        }
    }

    private func isLeftOut(_ frame: TimelineFrame) throws -> Bool {
        let database = context.database
        guard let row = try database.moments.rowID(for: frame.momentID),
            let moment = try database.moments.moments(rowIDs: [row])[row]
        else { return true }
        return OwnApp.isRecall(moment.bundleID) || moment.isEmptied
    }

    private func frame(for item: SearchItem) async throws -> TimelineFrame? {
        guard let saved = try TimelineEvidence.stored(item.source, database: context.database)
        else {
            return nil
        }
        switch saved {
        case .screen(let moment):
            guard TimelineEvidence.continues(saved, from: item.source), !moment.isEmptied else {
                return nil
            }
            let frames = try await MomentDetailSnapshot.frames(
                for: moment,
                database: context.database
            )
            guard
                let opening = await MomentDetailSnapshot.opening(
                    in: frames,
                    for: moment,
                    database: context.database
                )
            else { return nil }
            return TimelineFrame(
                record: frames[opening],
                momentID: moment.id,
                momentStart: moment.timestamp
            )
        case .audio(let record):
            guard record.endedAt > record.startedAt,
                TimelineEvidence.isSaved(item.source, database: context.database)
            else { return nil }
            let screen = try await TimelineEvidence.screen(
                during: RecentReplayWindow(start: record.startedAt, end: record.endedAt),
                context: context
            )
            guard let frame = screen.frame(at: record.startedAt), try !isLeftOut(frame) else {
                return nil
            }
            return frame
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
        return isBlack(canvas) ? nil : canvas.makeImage()
    }

    private static func isBlack(_ canvas: CGContext) -> Bool {
        guard let data = canvas.data else { return false }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<canvas.height).allSatisfy { row in
            (0..<canvas.width).allSatisfy { column in
                let pixel = bytes + row * canvas.bytesPerRow + column * 4
                return max(pixel[0], pixel[1], pixel[2]) <= darkestShown
            }
        }
    }
}
