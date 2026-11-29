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
    public let store: MomentStore
    private let provider: any ScreenSnapshotProvider
    private let exclusions: ExclusionList
    private let redactor: Redactor
    private var changeDetector = ChangeDetector()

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
        if snapshot.text.isEmpty && snapshot.windowTitle.isEmpty {
            return .nothingOnScreen
        }
        guard changeDetector.hasChanged(snapshot) else {
            return .unchanged
        }

        let moment = redactedMoment(from: snapshot)
        try store.insert(moment)
        changeDetector.markSaved(snapshot)
        return .saved(moment)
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
