import RecallStorage

enum IndexStatusLines {
    static func lines(for counts: EmbeddingCounts) -> [String] {
        [
            "Screen text: \(counts.indexedMoments) indexed, \(counts.pendingMoments) waiting, "
                + "\(counts.failedMoments) failed",
            "Transcripts: \(counts.indexedTranscripts) indexed, "
                + "\(counts.pendingTranscripts) waiting, \(counts.failedTranscripts) failed",
        ] + (counts.failedTotal > 0 ? [failedNote(counts.failedTotal)] : [])
    }

    static func failedNote(_ failed: Int) -> String {
        "\(failed) rows could not be embedded and are skipped. Keyword search still finds them. "
            + "`recall index retry-failed` queues them again."
    }
}
