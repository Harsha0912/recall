import Foundation
import RecallCore
import RecallScreen
import RecallStorage

public final class CapturePipeline {
    private let store: MomentStore
    private let provider: any ScreenSnapshotProvider
    private let exclusions: ExclusionList
    private let redactor: Redactor
    public let ocr: OCRFallback?
    public var readsPixels = true
    private let shortestUpdateGap: TimeInterval
    private var heldBase: Moment?
    private var changeDetector = ChangeDetector()
    private var lastSaved: (moment: Moment, snapshot: ScreenSnapshot)?
    private var lastSecrets: (window: [String?], secrets: [Redactor.Secret])?

    public init(
        provider: any ScreenSnapshotProvider,
        store: MomentStore,
        exclusions: ExclusionList,
        redactor: Redactor = Redactor(),
        ocr: OCRFallback? = nil,
        shortestUpdateGap: TimeInterval = 0
    ) {
        self.provider = provider
        self.store = store
        self.exclusions = exclusions
        self.redactor = redactor
        self.ocr = ocr
        self.shortestUpdateGap = shortestUpdateGap
    }

    @discardableResult
    public func captureOnce() throws -> CaptureOutcome {
        let next: ScreenSnapshot?
        do {
            next = try provider.snapshot()
        } catch {
            try finishHeld()
            throw error
        }
        guard var snapshot = next else {
            try finishHeld()
            ocr?.leaveWindow()
            return .nothingOnScreen
        }
        if let reason = ScreenPrivacy.reason(
            bundleID: snapshot.bundleID,
            windowTitle: snapshot.windowTitle,
            url: snapshot.url,
            exclusions: exclusions,
            isBrowser: snapshot.isBrowser
        ) {
            try finishHeld()
            ocr?.leaveWindow()
            return .excluded(reason)
        }
        var source = Moment.Source.accessibility
        if !readsPixels {
            ocr?.reset()
        } else if let text = ocr?.text(for: snapshot) {
            snapshot.text = text
            source = .ocr
        }
        if snapshot.text.isEmpty && snapshot.windowTitle.isEmpty {
            try finishHeld()
            return .nothingOnScreen
        }
        guard changeDetector.hasChanged(snapshot) else {
            guard let base = heldBase else { return .unchanged }
            if withinGap(snapshot, since: base) { return .held }
            return try flushHeld().map(CaptureOutcome.updated) ?? .unchanged
        }

        let carried = carriedSecrets(in: snapshot)
        if let last = lastSaved, last.moment.source == source,
            let kind = MomentMerge.kind(
                lastSaved: last.snapshot,
                lastSavedAt: last.moment.updatedAt ?? last.moment.timestamp,
                next: snapshot
            ),
            let grown = merged(with: snapshot, source: source, carrying: carried, kind: kind)
        {
            let base = heldBase ?? last.moment
            if kind == .grown && withinGap(snapshot, since: base) {
                heldBase = base
                remember(grown, from: snapshot, carrying: carried)
                return .held
            }
            guard try persist(grown) else { return .unchanged }
            remember(grown, from: snapshot, carrying: carried)
            return .updated(grown)
        }

        try flushHeld()
        let moment = redactedMoment(from: snapshot, source: source, carrying: carried)
        try store.insert(moment)
        remember(moment, from: snapshot, carrying: carried)
        return .saved(moment)
    }

    private func withinGap(_ snapshot: ScreenSnapshot, since base: Moment) -> Bool {
        let elapsed = snapshot.capturedAt.timeIntervalSince(base.updatedAt ?? base.timestamp)
        return elapsed >= 0 && elapsed < shortestUpdateGap
    }

    func finishHeld() throws {
        guard heldBase != nil else { return }
        try flushHeld()
        lastSaved = nil
        changeDetector = ChangeDetector()
        provider.forgetLastRead()
    }

    @discardableResult
    private func flushHeld() throws -> Moment? {
        guard heldBase != nil, let moment = lastSaved?.moment else { return nil }
        return try persist(moment) ? moment : nil
    }

    private func persist(_ moment: Moment) throws -> Bool {
        do {
            let saved = try store.update(moment, replacing: heldBase ?? lastSaved?.moment)
            heldBase = nil
            if !saved { forgetLastSaved() }
            return saved
        } catch {
            forgetLastSaved()
            throw error
        }
    }

    private func merged(
        with snapshot: ScreenSnapshot,
        source: Moment.Source,
        carrying carried: [Redactor.Secret],
        kind: MomentMerge.Kind
    ) -> Moment? {
        guard let last = lastSaved else { return nil }
        var grown = redactedMoment(from: snapshot, source: source, carrying: carried)
        let screen = grown.text
        if kind == .scrolled {
            grown.text = MomentMerge.carry(last.moment.text, into: screen)
        } else {
            grown.text = MomentMerge.carry(
                last.moment.text,
                into: screen,
                except: last.snapshot.text
            )
        }
        let fits = grown.text.count <= MomentMerge.maximumMergedCharacters
        guard fits || (kind == .grown && grown.text == screen) else { return nil }
        grown.id = last.moment.id
        grown.timestamp = last.moment.timestamp
        grown.updatedAt = snapshot.capturedAt
        return grown
    }

    private func remember(
        _ moment: Moment,
        from snapshot: ScreenSnapshot,
        carrying carried: [Redactor.Secret]
    ) {
        changeDetector.markSaved(snapshot)
        lastSaved = (moment, snapshot)
        let found = redactor.secrets(in: snapshot.text).flatMap(Self.lines(of:))
        lastSecrets = (Self.window(of: snapshot), found + carried.filter { !found.contains($0) })
    }

    private func carriedSecrets(in snapshot: ScreenSnapshot) -> [Redactor.Secret] {
        guard let last = lastSecrets, last.window == Self.window(of: snapshot) else { return [] }
        return last.secrets.filter { snapshot.text.contains($0.text) }
    }

    private static func window(of snapshot: ScreenSnapshot) -> [String?] {
        [snapshot.bundleID, snapshot.windowTitle, snapshot.url]
    }

    private static func lines(of secret: Redactor.Secret) -> [Redactor.Secret] {
        secret.text.split(whereSeparator: \.isNewline)
            .filter { $0.count >= minimumCarriedLength }
            .map { Redactor.Secret(text: String($0), mask: secret.mask) }
    }

    private static let minimumCarriedLength = 8

    public func forgetLastSaved() {
        heldBase = nil
        lastSaved = nil
        lastSecrets = nil
        changeDetector = ChangeDetector()
        provider.forgetLastRead()
        ocr?.reset()
    }

    public func momentCount() throws -> Int {
        try store.count()
    }

    private func redactedMoment(
        from snapshot: ScreenSnapshot,
        source: Moment.Source,
        carrying carried: [Redactor.Secret]
    ) -> Moment {
        let longestFirst = carried.sorted { $0.text.count > $1.text.count }
        let premasked = Self.masking(longestFirst, in: snapshot.text)
        let text = Self.masking(longestFirst, in: redactor.redactURL(premasked))
        return Moment(
            timestamp: snapshot.capturedAt,
            appName: snapshot.appName,
            bundleID: snapshot.bundleID,
            windowTitle: redactor.redactURL(snapshot.windowTitle),
            url: snapshot.url.map(redactor.redactURL),
            text: text,
            source: source
        )
    }

    private static func masking(_ secrets: [Redactor.Secret], in text: String) -> String {
        secrets.reduce(text) { masked, secret in
            masked.replacingOccurrences(of: secret.text, with: secret.mask)
        }
    }
}
