import Foundation
import RecallCore
import RecallScreen
import RecallStorage

public final class CapturePipeline {
    private let store: MomentStore
    private let provider: any ScreenSnapshotProvider
    private let exclusions: ExclusionList
    private let redactor: Redactor
    private var changeDetector = ChangeDetector()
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

    @discardableResult
    public func captureOnce() throws -> CaptureOutcome {
        guard let snapshot = try provider.snapshot() else {
            return .nothingOnScreen
        }
        if let reason = ScreenPrivacy.reason(
            bundleID: snapshot.bundleID,
            windowTitle: snapshot.windowTitle,
            url: snapshot.url,
            exclusions: exclusions,
            isBrowser: snapshot.isBrowser
        ) {
            return .excluded(reason)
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

    private func remember(_ moment: Moment, from snapshot: ScreenSnapshot) {
        changeDetector.markSaved(snapshot)
        lastSaved = (moment, snapshot)
    }

    public func forgetLastSaved() {
        lastSaved = nil
        changeDetector = ChangeDetector()
    }

    public func momentCount() throws -> Int {
        try store.count()
    }

    private func redactedMoment(from snapshot: ScreenSnapshot) -> Moment {
        Moment(
            timestamp: snapshot.capturedAt,
            appName: snapshot.appName,
            bundleID: snapshot.bundleID,
            windowTitle: redactor.redact(snapshot.windowTitle),
            url: snapshot.url.map(redactor.redactURL),
            text: redactor.redact(snapshot.text),
            source: .accessibility
        )
    }
}
