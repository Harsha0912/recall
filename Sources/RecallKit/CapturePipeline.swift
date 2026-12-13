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
    private var changeDetector = ChangeDetector()
    private var lastSaved: (moment: Moment, snapshot: ScreenSnapshot)?

    public init(
        provider: any ScreenSnapshotProvider,
        store: MomentStore,
        exclusions: ExclusionList,
        redactor: Redactor = Redactor(),
        ocr: OCRFallback? = nil
    ) {
        self.provider = provider
        self.store = store
        self.exclusions = exclusions
        self.redactor = redactor
        self.ocr = ocr
    }

    @discardableResult
    public func captureOnce() throws -> CaptureOutcome {
        guard var snapshot = try provider.snapshot() else {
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
            return .nothingOnScreen
        }
        guard changeDetector.hasChanged(snapshot) else {
            return .unchanged
        }

        if let grown = merged(with: snapshot, source: source) {
            try store.update(grown)
            remember(grown, from: snapshot)
            return .updated(grown)
        }

        let moment = redactedMoment(from: snapshot, source: source)
        try store.insert(moment)
        remember(moment, from: snapshot)
        return .saved(moment)
    }

    private func merged(with snapshot: ScreenSnapshot, source: Moment.Source) -> Moment? {
        guard let last = lastSaved, last.moment.source == source,
            let kind = MomentMerge.kind(
                lastSaved: last.snapshot,
                lastSavedAt: last.moment.updatedAt ?? last.moment.timestamp,
                next: snapshot
            )
        else { return nil }
        var grown = redactedMoment(from: snapshot, source: source)
        if kind == .scrolled {
            grown.text = MomentMerge.carry(last.moment.text, into: grown.text)
        }
        guard kind == .grown || grown.text.count <= MomentMerge.maximumMergedCharacters
        else { return nil }
        grown.id = last.moment.id
        grown.timestamp = last.moment.timestamp
        grown.updatedAt = snapshot.capturedAt
        return grown
    }

    private func remember(_ moment: Moment, from snapshot: ScreenSnapshot) {
        changeDetector.markSaved(snapshot)
        lastSaved = (moment, snapshot)
    }

    public func forgetLastSaved() {
        lastSaved = nil
        changeDetector = ChangeDetector()
        ocr?.reset()
    }

    public func momentCount() throws -> Int {
        try store.count()
    }

    private func redactedMoment(from snapshot: ScreenSnapshot, source: Moment.Source) -> Moment {
        Moment(
            timestamp: snapshot.capturedAt,
            appName: snapshot.appName,
            bundleID: snapshot.bundleID,
            windowTitle: redactor.redact(snapshot.windowTitle),
            url: snapshot.url.map(redactor.redactURL),
            text: source == .ocr
                ? redactor.redactURL(snapshot.text) : redactor.redact(snapshot.text),
            source: source
        )
    }
}
