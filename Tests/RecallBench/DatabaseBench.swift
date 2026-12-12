import Foundation
import RecallCore
import RecallStorage

enum DatabaseBench {
    static func open(_ folder: URL) throws -> RecallDatabase {
        var random = SystemRandomNumberGenerator()
        let key = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &random) })
        return try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key))
    }

    static func moment(at date: Date, characters: Int, seed: UInt64) -> Moment {
        Moment(
            timestamp: date,
            appName: "Editor",
            bundleID: "com.example.editor",
            windowTitle: "Made up window \(seed % 50)",
            text: MadeUpText.page(characters: characters, seed: seed),
            source: .accessibility
        )
    }

    static func run(scratch: URL, interval: Double, history: Int, audioHistory: Int) throws {
        print("== Database (SQLCipher, WAL)")
        let folder = scratch.appendingPathComponent("db-\(UUID().uuidString)")
        let database = try open(folder)
        defer { try? FileManager.default.removeItem(at: folder) }

        let start = Date().addingTimeInterval(-Double(history) * 10)
        var seed: UInt64 = 1
        report(
            try measure("moments.insert, 5,000 characters", calls: 50, warmup: 0) {
                seed += 1
                try database.moments.insert(
                    moment(
                        at: start.addingTimeInterval(Double(seed)),
                        characters: 5_000,
                        seed: seed
                    )
                )
            },
            every: interval
        )
        var grown = moment(at: Date(), characters: 20_000, seed: 999)
        try database.moments.insert(grown)
        report(
            try measure("moments.update (merge), 20,000 characters", calls: 50, warmup: 0) {
                seed += 1
                grown.text += "\nmore line \(seed)"
                grown.updatedAt = Date()
                try database.moments.update(grown)
            },
            every: interval
        )

        let fillStart = Clock.wall()
        try database.inTransaction {
            for index in 0..<history {
                seed += 1
                try database.moments.insert(
                    moment(
                        at: start.addingTimeInterval(Double(index) * 10),
                        characters: 3_000,
                        seed: seed % 500
                    )
                )
            }
        }
        let model = "bench-model@00000000"
        let pending = try database.embeddings.pendingMoments(
            model: model,
            settledBefore: Date().addingTimeInterval(3_600),
            limit: history + 1_000
        )
        let vector = [[Float]](repeating: [Float](repeating: 0.05, count: 384), count: 2)
        for row in pending {
            _ = try database.embeddings.save(vector, for: row, model: model)
        }
        print(
            String(
                format: "  filled %d moments of 3,000 characters and their vectors in %.1f s",
                history,
                Clock.wall() - fillStart
            )
        )
        report(
            try measure("embeddings.pendingMoments, nothing pending, \(history) moments", calls: 10)
            {
                _ = try database.embeddings.pendingMoments(
                    model: model,
                    settledBefore: Date(),
                    limit: 16
                )
            },
            every: 30
        )
        report(
            try measure("embeddings.counts, \(history) moments", calls: 10) {
                _ = try database.embeddings.counts(model: model)
            },
            every: 30
        )
        report(
            try measure("moments.count, \(history) moments", calls: 10) {
                _ = try database.moments.count()
            },
            every: nil
        )
        report(
            try measure("moments.search, a word in every moment, \(history) moments", calls: 5) {
                _ = try database.moments.search("budget", limit: 60)
            },
            every: nil
        )
        report(
            try measure("moments.search, words in 1 of 50 moments, \(history) moments", calls: 5) {
                _ = try database.moments.search("window 7", limit: 60)
            },
            every: nil
        )

        let audioStart = Date().addingTimeInterval(-Double(audioHistory) * 30)
        try database.inTransaction {
            for index in 0..<audioHistory {
                let begin = audioStart.addingTimeInterval(Double(index) * 30)
                let segment = try database.audioSegments.insert(
                    AudioSegment(
                        stream: index % 5 == 0 ? .system : .mic,
                        file: "media/audio/2026-12-01/\(index).m4a.enc",
                        startedAt: begin,
                        endedAt: begin.addingTimeInterval(30),
                        bytes: 90_000
                    )
                )
                _ = try database.transcripts.insert(
                    TranscriptRecord(
                        audioSegmentID: segment.id,
                        stream: segment.stream,
                        startedAt: begin,
                        endedAt: begin.addingTimeInterval(5),
                        speaker: "Me",
                        text: index % 3 == 0 ? "" : "made up words number \(index)"
                    )
                )
            }
        }
        report(
            try measure(
                "transcripts.pendingAudioSegments(limit 1000), \(audioHistory) segments",
                calls: 10
            ) {
                _ = try database.transcripts.pendingAudioSegments(limit: 1_000)
            },
            every: interval
        )
        report(
            try measure("transcripts.pendingAudioSegments(stream, limit 1), same", calls: 10) {
                _ = try database.transcripts.pendingAudioSegments(stream: .mic, limit: 1)
            },
            every: nil
        )
    }
}
