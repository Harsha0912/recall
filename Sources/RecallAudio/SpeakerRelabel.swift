import Foundation
import RecallStorage

/// Picks new speaker names for a finished stretch from the offline
/// diarizer, while keeping the names people already saw.
///
/// Live chunks get names right away from the live diarizer. When a longer
/// stretch ends, the offline diarizer groups every voice of the stretch at
/// once, which bench/ found more accurate. This moves the names over to that
/// grouping: each offline speaker takes the live name it shares the most
/// speech with, and the speaker with the most speech chooses first. An
/// offline speaker whose best name is already taken gets a new name. A row
/// the offline diarizer did not cover keeps its live name.
public enum SpeakerRelabel {
    /// The rows whose speaker changes, with the new name set.
    ///
    /// - Parameters:
    ///   - records: The saved rows of the stretch, in any order.
    ///   - turns: The offline diarizer's turns, in seconds from `stretchStart`.
    ///   - labels: The stream's names, which hand out any new name.
    public static func changedRecords(
        _ records: [TranscriptRecord],
        turns: [SpeakerTurn],
        stretchStart: Date,
        labels: inout SpeakerLabels
    ) -> [TranscriptRecord] {
        let segments = records.map {
            TranscriptSegment(
                start: $0.startedAt.timeIntervalSince(stretchStart),
                end: $0.endedAt.timeIntervalSince(stretchStart),
                text: ""
            )
        }
        let offlineIDs = SpeakerAssignment.speakerIDs(for: segments, turns: turns)
        let names = newNames(
            records: records,
            offlineIDs: offlineIDs,
            stretchStart: stretchStart,
            labels: &labels
        )
        var changed: [TranscriptRecord] = []
        for (record, offlineID) in zip(records, offlineIDs) {
            guard let offlineID, let name = names[offlineID], name != record.speaker else {
                continue
            }
            var updated = record
            updated.speaker = name
            changed.append(updated)
        }
        return changed
    }

    /// The name each offline speaker gets.
    private static func newNames(
        records: [TranscriptRecord],
        offlineIDs: [String?],
        stretchStart: Date,
        labels: inout SpeakerLabels
    ) -> [String: String] {
        var speech: [String: TimeInterval] = [:]
        var shared: [String: [String: TimeInterval]] = [:]
        for (record, offlineID) in zip(records, offlineIDs) {
            guard let offlineID else { continue }
            let seconds = record.endedAt.timeIntervalSince(record.startedAt)
            speech[offlineID, default: 0] += seconds
            if let live = record.speaker {
                shared[offlineID, default: [:]][live, default: 0] += seconds
            }
        }
        // Most speech first. Ties go by ID, so the result is always the same.
        let order = speech.keys.sorted {
            speech[$0] == speech[$1] ? $0 < $1 : speech[$0, default: 0] > speech[$1, default: 0]
        }
        var names: [String: String] = [:]
        var taken: Set<String> = []
        for offlineID in order {
            let candidates = (shared[offlineID] ?? [:]).sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }
            var name = candidates.first { !taken.contains($0.key) }?.key ?? ""
            var attempt = 0
            while name.isEmpty || taken.contains(name) {
                // A fresh ID per stretch and attempt, so `labels` hands out a
                // name nobody in this stretch has.
                let freshID =
                    "stretch \(stretchStart.timeIntervalSince1970) \(offlineID) \(attempt)"
                name = labels.label(for: freshID) ?? ""
                attempt += 1
            }
            names[offlineID] = name
            taken.insert(name)
        }
        return names
    }
}
