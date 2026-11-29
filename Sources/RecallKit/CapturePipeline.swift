import Foundation
import RecallCore
import RecallScreen
import RecallStorage

/// Turns what is on screen into a saved moment, in one fixed order:
/// snapshot, exclusion check, change check, redaction, storage.
///
/// The app and the CLI both call this, so neither can skip a step. Excluded
/// windows are dropped before anything else touches them, and redaction runs
/// right before storage, so no secret reaches the database.
///
/// Use one pipeline from one place at a time. It remembers the last saved
/// snapshot to skip repeats, and that memory is not shared between threads.
public final class CapturePipeline {
    private let store: MomentStore
    private let provider: any ScreenSnapshotProvider
    private let exclusions: ExclusionList
    private let redactor: Redactor
    private var changeDetector = ChangeDetector()
    /// The last saved moment and the raw snapshot it came from, kept in
    /// memory so streaming text can update that moment (see `MomentMerge`).
    private var lastSaved: (moment: Moment, snapshot: ScreenSnapshot)?

    public init(
        provider: any ScreenSnapshotProvider,
        store: MomentStore,
        exclusions: ExclusionList,
        redactor: Redactor = Redactor()
    ) {
        self.provider = provider
        self.store = store
        self.exclusions = exclusions
        self.redactor = redactor
    }

    /// Reads the screen once and saves it if it should be kept.
    @discardableResult
    public func captureOnce() throws -> CaptureOutcome {
        guard let snapshot = try provider.snapshot() else {
            return .nothingOnScreen
        }
        if let reason = exclusions.exclusionReason(
            bundleID: snapshot.bundleID,
            windowTitle: snapshot.windowTitle,
            url: snapshot.url
        ) {
            return .excluded(reason)
        }
        // Fail closed: without the address we cannot check the blocked
        // sites, so a browser page we cannot place is not saved at all.
        if BrowserURLReader.isBrowser(bundleID: snapshot.bundleID) && snapshot.url == nil {
            return .excluded(.browserURLUnavailable)
        }
        if snapshot.text.isEmpty && snapshot.windowTitle.isEmpty {
            return .nothingOnScreen
        }
        guard changeDetector.hasChanged(snapshot) else {
            return .unchanged
        }

        if let last = lastSaved,
            MomentMerge.shouldUpdate(
                lastSaved: last.snapshot,
                lastSavedAt: last.moment.updatedAt ?? last.moment.timestamp,
                next: snapshot
            )
        {
            var grown = redactedMoment(from: snapshot)
            grown.id = last.moment.id
            grown.timestamp = last.moment.timestamp
            grown.updatedAt = snapshot.capturedAt
            try store.update(grown)
            remember(grown, from: snapshot)
            return .updated(grown)
        }

        let moment = redactedMoment(from: snapshot)
        try store.insert(moment)
        remember(moment, from: snapshot)
        return .saved(moment)
    }

    /// Called only after a successful write, so a failed write is retried.
    private func remember(_ moment: Moment, from snapshot: ScreenSnapshot) {
        changeDetector.markSaved(snapshot)
        lastSaved = (moment, snapshot)
    }

    /// How many moments the database holds. The app asks once at launch and
    /// then adds one for each saved moment, instead of counting every tick.
    public func momentCount() throws -> Int {
        try store.count()
    }

    /// Window titles and URLs can hold secrets too, for example a token in a
    /// link, so all three get redacted.
    private func redactedMoment(from snapshot: ScreenSnapshot) -> Moment {
        Moment(
            timestamp: snapshot.capturedAt,
            appName: snapshot.appName,
            bundleID: snapshot.bundleID,
            windowTitle: redactor.redact(snapshot.windowTitle),
            url: snapshot.url.map(redactor.redact),
            text: redactor.redact(snapshot.text),
            source: .accessibility
        )
    }
}
