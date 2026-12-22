import Foundation
import RecallCore
import RecallKit
import RecallStorage

private struct NoTime: Error {}

private func now(_ environment: [String: String]) throws -> Date {
    guard let seconds = Double(environment["RECALL_TEST_NOW"] ?? "") else { throw NoTime() }
    return Date(timeIntervalSince1970: seconds)
}

func deleteRecent(
    in folder: URL,
    keyStore: any KeyStore,
    environment: [String: String]
) throws {
    _ = try RecentDeleter(
        database: RecallDatabase.open(in: folder, keyStore: keyStore),
        mediaFolder: MediaFolder(dataDirectory: folder),
        playbackFolder: folder.appendingPathComponent("playback")
    ).delete(from: now(environment).addingTimeInterval(-600), to: .distantFuture)
}

func cleanUp(in folder: URL, keyStore: any KeyStore, environment: [String: String]) throws {
    _ = try RetentionJob(
        database: RecallDatabase.open(in: folder, keyStore: keyStore),
        mediaFolder: MediaFolder(dataDirectory: folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90)
    ).run(now: now(environment))
}
