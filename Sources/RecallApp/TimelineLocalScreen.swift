import Foundation
import RecallCore
import RecallKit
import RecallStorage

enum TimelineLocalScreen {
    static let throttle: TimeInterval = 0.5

    static func hidden(in context: CaptureContext) throws -> ShareFilter {
        let folder = context.dataDirectory
        return try ConfigFile.claudeFilter(in: folder)
            ?? RecallConfig(dataDirectory: folder).claudeHidden
    }

    static func hideRulesUnchanged(in context: CaptureContext) throws -> () -> Bool {
        func rules() throws -> ShareFilter {
            var rules = try hidden(in: context)
            rules.windowCopies = nil
            return rules
        }
        let original = try rules()
        return { (try? rules()) == original }
    }

    static func spans(of evidence: TimelineEvidence, window: RecentReplayWindow?)
        -> [(start: Date, end: Date)]
    {
        if let window {
            return window.duration > 0 ? [(start: window.start, end: window.end)] : []
        }
        return evidence.selection.stretches.map {
            (start: $0.start, end: max($0.end, $0.start.addingTimeInterval(LocalPlayLookup.tick)))
        }
    }

    static func shows(in window: RecentReplayWindow, context: CaptureContext) async -> Bool {
        guard window.duration > 0 else { return false }
        return await Task.detached(priority: .utility) {
            guard let hidden = try? Self.hidden(in: context) else { return false }
            let reader = CoverageReader(
                database: context.database.hiding(hidden),
                files: context.mediaFiles
            )
            let frames = try? reader.localOnlyFrames(
                from: window.start.addingTimeInterval(-LocalPlayLookup.hold),
                to: window.end
            )
            return frames?.isEmpty == false
        }.value
    }

    static func displays(of evidence: TimelineEvidence) -> Set<UInt32> {
        Set(evidence.frames.flatMap { $0.map(\.record.displayID) })
    }

    static func preferred(in evidence: TimelineEvidence?, at place: TimelinePlace?) -> UInt32? {
        guard let evidence, let place, evidence.frames.indices.contains(place.stretch) else {
            return nil
        }
        let shown = Set(evidence.frames[place.stretch].map(\.record.displayID))
        return shown.count == 1 ? shown.first : nil
    }
}

extension TimelineSelection {
    init?(silent window: RecentReplayWindow) {
        guard window.duration > 0 else { return nil }
        let stretch = TimelineStretch(
            start: window.start,
            end: window.end,
            periods: [],
            bounded: true
        )
        stretches = [stretch]
        starts = [0]
        length = stretch.length
    }
}
